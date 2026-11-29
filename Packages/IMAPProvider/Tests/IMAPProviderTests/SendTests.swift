import Foundation
import MailCore
import Testing

@testable import IMAPProvider

struct SMTPTests {
    static let message = [
        "From: Dana <dana@icloud.com>", "To: noa@example.com, \"Levi, Avi\" <avi@example.com>",
        "Bcc: boss@example.com,", " secret@example.com", "Subject: Hi", "Message-ID: <m1@icloud.com>", "",
        ".hidden line", "bye",
    ].joined(separator: "\r\n")

    /// Submitting a message to iCloud, as Apple documents it: port 587, STARTTLS, then AUTH PLAIN.
    static let submission = #"""
        S: 220 p00-smtp.mail.me.com ESMTP
        C: EHLO goodmail.app
        S: 250-p00-smtp.mail.me.com
        S: 250-SIZE 28311552
        S: 250 STARTTLS
        C: STARTTLS
        S: 220 Ready to start TLS
        C: <TLS>
        C: EHLO goodmail.app
        S: 250-p00-smtp.mail.me.com
        S: 250 AUTH PLAIN LOGIN
        C: AUTH PLAIN AGRhbmFAaWNsb3VkLmNvbQBhYmNkLWVmZ2gtaWprbC1tbm9w
        S: 235 Authentication successful
        C: MAIL FROM:<dana@icloud.com>
        S: 250 OK
        C: RCPT TO:<noa@example.com>
        S: 250 OK
        C: RCPT TO:<avi@example.com>
        S: 250 OK
        C: RCPT TO:<boss@example.com>
        S: 250 OK
        C: RCPT TO:<secret@example.com>
        S: 250 OK
        C: DATA
        S: 354 End data with <CR><LF>.<CR><LF>
        C: From: Dana <dana@icloud.com>\r\nTo: noa@example.com, "Levi, Avi" <avi@example.com>\r\nSubject: Hi\r\nMessage-ID: <m1@icloud.com>\r\n\r\n..hidden line\r\nbye\r\n.
        S: 250 Message accepted
        C: QUIT
        S: 221 Bye
        """#

    private func client(_ transcript: String) -> SMTPClient {
        let transport = ScriptedTransport(transcript: transcript)
        return SMTPClient(credentials: IMAPClientTests.credentials, security: .startTLS) { transport }
    }

    @Test func submitsOverTLSWithoutTheBcc() async throws {
        let envelope = try #require(SMTPEnvelope(Data(Self.message.utf8)))
        #expect(
            envelope.recipients == ["noa@example.com", "avi@example.com", "boss@example.com", "secret@example.com"])
        try await client(Self.submission).send(envelope)
    }

    @Test func anAddressWhoseNameIsNotASCIIGoesOnlyAsUTF8() async throws {
        let raw = "From: dana@icloud.com\r\nTo: דנה@xn--4dbrk0ce.co.il\r\nSubject: Hi\r\n\r\nbye"
        let envelope = try #require(SMTPEnvelope(Data(raw.utf8)))
        #expect(envelope.recipients == ["דנה@xn--4dbrk0ce.co.il"])
        let login = Self.submission.split(separator: "\n").prefix(13).joined(separator: "\n")
        let utf8 =
            login.replacing("S: 250 AUTH PLAIN LOGIN", with: "S: 250-AUTH PLAIN LOGIN\nS: 250 SMTPUTF8")
                + """

                C: MAIL FROM:<dana@icloud.com> SMTPUTF8
                S: 250 OK
                C: RCPT TO:<דנה@xn--4dbrk0ce.co.il>
                S: 250 OK
                C: DATA
                S: 354 Go ahead
                C: \(raw.replacing("\r\n", with: "\\r\\n"))\\r\\n.
                S: 250 Message accepted
                C: QUIT
                S: 221 Bye
                """
        try await client(utf8).send(envelope)
        await #expect(throws: SMTPError.noUTF8Addresses) { try await client(login).send(envelope) }
    }

    @Test func thePasswordNeverGoesOutInTheClear() async throws {
        let envelope = try #require(SMTPEnvelope(Data(Self.message.utf8)))
        let plain = "S: 220 hi\nC: EHLO goodmail.app\nS: 250-hi\nS: 250 AUTH PLAIN"
        await #expect(throws: SMTPError.insecure) { try await client(plain).send(envelope) }
    }

    @Test func aRejectedPasswordIsAnAuthenticationFailure() async throws {
        let envelope = try #require(SMTPEnvelope(Data(Self.message.utf8)))
        let transcript =
            Self.submission.split(separator: "\n").prefix(12).joined(separator: "\n")
            + "\nS: 535 5.7.8 Authentication credentials invalid"
        await #expect(throws: SMTPError.authenticationFailed) { try await client(transcript).send(envelope) }
    }

    @Test func dataEndsLinesWithCRLFAndDoublesLeadingDots() {
        #expect(SMTPEnvelope.dotStuffed(Data("a\n.b\r\n..c".utf8)) == Data("a\r\n..b\r\n...c\r\n".utf8))
        #expect(SMTPEnvelope(Data("To: a@b.c\r\n\r\nno sender".utf8)) == nil)
    }

    @Test func multilineRepliesAreOneReply() throws {
        var reader = SMTPReader()
        reader.append(Data("250-one\r\n250-two\r\n".utf8))
        #expect(try reader.next() == nil)
        reader.append(Data("250 three\r\n221\r\n".utf8))
        #expect(try reader.next() == SMTPReply(code: 250, lines: ["one", "two", "three"]))
        #expect(try reader.next() == SMTPReply(code: 221, lines: [""]))
    }
}

struct ICloudSendTests {
    @Test func sentMailIsFiledInSentAndIndexedInItsThread() async throws {
        let index = MemoryIndex()
        let raw = SMTPTests.message
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("Sent Messages", tag: 5, uidValidity: 9),
                #"C: A6 UID SEARCH HEADER Message-ID "<m1@icloud.com>""#,
                "S: * SEARCH",
                "S: A6 OK",
                #"C: A7 APPEND "Sent Messages" (\Seen) {\#(raw.utf8.count)}"#,
                "S: + Ready for literal data",
                "C: " + raw.replacing("\r\n", with: "\\r\\n"),
                "S: A7 OK [APPENDUID 9 12] APPEND completed",
            ].joined(separator: "\n"),
            smtp: SMTPTests.submission, index: index)

        try await client.send(Data(raw.utf8), inThread: "a0@x")
        #expect(index.all.isEmpty, "the copy is filed once the message counts as sent")
        await client.fileSent(Data(raw.utf8), inThread: "a0@x")

        #expect(
            index.all == [
                MessageIndexEntry(
                    key: MessageKey(folder: "Sent Messages", uidValidity: 9, uid: 12).rawValue, threadID: "a0@x",
                    internetMessageID: "m1@icloud.com")
            ])
    }

    @Test func aMessageICloudFiledItselfIsntFiledTwice() async throws {
        let index = MemoryIndex()
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("Sent Messages", tag: 5, uidValidity: 9),
                #"C: A6 UID SEARCH HEADER Message-ID "<m1@icloud.com>""#,
                "S: * SEARCH 12",
                "S: A6 OK",
            ].joined(separator: "\n"),
            smtp: SMTPTests.submission, index: index)
        try await client.send(Data(SMTPTests.message.utf8), inThread: nil)
        await client.fileSent(Data(SMTPTests.message.utf8), inThread: nil)
        #expect(index.all.isEmpty, "the next changes(since:) indexes iCloud's copy")
    }

    @Test func savingADraftReplacesTheOldOne() async throws {
        let index = MemoryIndex([
            MessageIndexEntry(key: MessageKey(folder: "Drafts", uidValidity: 4, uid: 7).rawValue, threadID: "d@x")
        ])
        let raw = "From: dana@icloud.com\r\nMessage-ID: <d2@x>\r\n\r\nhi"
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                #"C: A5 APPEND "Drafts" (\Draft \Seen) {\#(raw.utf8.count)}"#,
                "S: + go",
                "C: " + raw.replacing("\r\n", with: "\\r\\n"),
                "S: A5 OK [APPENDUID 4 8] APPEND completed",
                #"C: A6 LIST "" "*""#,
                #"S: * LIST (\HasNoChildren \Drafts) "/" "Drafts""#,
                "S: A6 OK",
                IMAPClientTests.select("Drafts", tag: 7, uidValidity: 4),
                #"C: A8 UID STORE 7 +FLAGS.SILENT (\Deleted)"#,
                "S: A8 OK",
                "C: A9 UID EXPUNGE 7",
                "S: * 1 EXPUNGE",
                "S: A9 OK",
            ].joined(separator: "\n"),
            index: index)

        let old = Message.ID(
            accountID: IMAPClientTests.account,
            messageID: MessageKey(folder: "Drafts", uidValidity: 4, uid: 7).rawValue)
        let saved = try await client.saveDraft(Data(raw.utf8), inThread: "d@x", replacing: old)

        let key = MessageKey(folder: "Drafts", uidValidity: 4, uid: 8).rawValue
        #expect(saved == Message.ID(accountID: IMAPClientTests.account, messageID: key), "for the next save to replace")
        #expect(
            index.all.map(\.key) == [old.messageID, key],
            "the old draft's entry is how the next changes(since:) knows its thread")
        #expect(index.all.map(\.threadID) == ["d@x", "d@x"])
    }
}
