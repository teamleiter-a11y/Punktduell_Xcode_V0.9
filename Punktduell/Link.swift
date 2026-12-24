import Foundation
import MultipeerConnectivity

final class Link: NSObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    static let service = "punktduell-v8"
    let selfID = MCPeerID(displayName: "Punktduell-" + String(UUID().uuidString.prefix(5)))
    lazy var session: MCSession = {
        let s = MCSession(peer: selfID, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self; return s
    }()
    var advertiser: MCNearbyServiceAdvertiser?
    var browser: MCNearbyServiceBrowser?
    var status: ((String) -> Void)?
    var connected: ((Bool) -> Void)?
    var incoming: ((Packet) -> Void)?
    var code = ""
    private var selected: MCPeerID?
    private var online = false
    var isHost: Bool { advertiser != nil }
    func host(_ code: String) {
        self.code = code
        advertiser = MCNearbyServiceAdvertiser(peer: selfID, discoveryInfo: ["code": code], serviceType: Self.service)
        advertiser?.delegate = self; advertiser?.startAdvertisingPeer()
    }
    func join(_ code: String) {
        self.code = code
        browser = MCNearbyServiceBrowser(peer: selfID, serviceType: Self.service)
        browser?.delegate = self; browser?.startBrowsingForPeers()
    }
    func stop() {
        advertiser?.stopAdvertisingPeer(); browser?.stopBrowsingForPeers(); session.disconnect()
        advertiser = nil; browser = nil
    }
    func send(_ packet: Packet) {
        guard let data = try? JSONEncoder().encode(packet), !session.connectedPeers.isEmpty else { return }
        do { try session.send(data, toPeers: session.connectedPeers, with: .reliable) }
        catch { status?("Verbindung unterbrochen. Bitte neu verbinden.") }
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            guard self.advertiser === advertiser, self.selected == nil,
                context == Data(self.code.utf8) else { invitationHandler(false, nil); return }
            self.selected = peerID
            self.status?("Verbinde …")
            invitationHandler(true, self.session)
        }
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async { self.status?("Raum nicht verfügbar. Prüfe WLAN und den Zugriff aufs lokale Netzwerk.") }
    }
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        DispatchQueue.main.async {
            guard self.browser === browser, self.selected == nil, info?["code"] == self.code else { return }
            self.selected = peerID
            self.status?("Raum gefunden. Verbinde …")
            browser.invitePeer(peerID, to: self.session, withContext: Data(self.code.utf8), timeout: 15)
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async { self.status?("Suche nicht verfügbar. Prüfe WLAN und den Zugriff aufs lokale Netzwerk.") }
    }
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard peerID == self.selected else { return }
            if state == .connected {
                self.online = true
                self.advertiser?.stopAdvertisingPeer(); self.browser?.stopBrowsingForPeers()
                self.connected?(true)
            } else if state == .notConnected {
                self.selected = nil
                if self.online {
                    self.online = false; self.connected?(false)
                } else {
                    self.status?(self.isHost ? "Verbindung fehlgeschlagen. Warte auf Mitspieler …" : "Verbindung fehlgeschlagen. Bitte zurück und erneut beitreten.")
                }
            }
        }
    }
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count < 20_000, let packet = try? JSONDecoder().decode(Packet.self, from: data) else { return }
        DispatchQueue.main.async {
            guard peerID == self.selected else { return }
            self.incoming?(packet)
        }
    }
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
