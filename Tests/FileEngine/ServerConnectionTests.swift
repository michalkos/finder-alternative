import Foundation
import Testing
@testable import Pairpane

struct ServerConnectionTests {
    @Test func addressesWithoutAProtocolUseSMB() {
        #expect(ServerConnection.url(from: " nas.local/Media ")?.absoluteString == "smb://nas.local/Media")
        #expect(ServerConnection.url(from: "nfs://10.0.0.2/exports")?.absoluteString == "nfs://10.0.0.2/exports")
        #expect(ServerConnection.url(from: "smb://nas/My Share")?.path(percentEncoded: false) == "/My Share")
        #expect(ServerConnection.url(from: "") == nil)
        #expect(ServerConnection.url(from: "smb://") == nil)
    }

    @Test func recentsPutTheLatestFirstOnceWithoutPasswords() throws {
        let nas = try #require(URL(string: "smb://nas/Media"))
        var recents = ServerConnection.recording(nas, in: ["afp://old", "smb://nas/Media"])
        #expect(recents == ["smb://nas/Media", "afp://old"])
        recents = ServerConnection.recording(try #require(URL(string: "smb://me:secret@nas/Backup")), in: recents)
        #expect(recents.first == "smb://me@nas/Backup")
        let many = (0..<20).map { "smb://host\($0)" }
        #expect(ServerConnection.recording(nas, in: many).count == ServerConnection.recentCapacity)
    }

    @Test func sameShareIgnoresCaseCredentialsAndSlashes() throws {
        let mounted = try #require(URL(string: "smb://ME@NAS.local/media/"))
        #expect(ServerConnection.isSameShare(mounted, try #require(URL(string: "smb://nas.local/Media"))))
        #expect(!ServerConnection.isSameShare(mounted, try #require(URL(string: "smb://nas.local/Backup"))))
        #expect(!ServerConnection.isSameShare(mounted, try #require(URL(string: "afp://nas.local/Media"))))
    }

    @Test func cancelledSignInIsNotAnError() {
        #expect(ServerConnection.MountError(status: ECANCELED).isCancellation)
        #expect(!ServerConnection.MountError(status: EHOSTUNREACH).isCancellation)
        #expect(ServerConnection.MountError(status: ECONNREFUSED).errorDescription == "Connection refused.")
    }
}
