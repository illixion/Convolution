/*
 Hypnos - Persistence and Keyring for paired Convolution peers.

 Peer metadata lives in `HypnosDefaults.store`; per-direction 256-bit tokens live in
 `KeychainStore` (one outbound token for connecting to the peer, one inbound token for
 authenticating connections from the peer).
 */

import DebugTrace
import Foundation
import RAVECompanion

final class PeerDeviceStore: @unchecked Sendable {
    static let shared = PeerDeviceStore()

    let keyring = RAVECompanionKeyring<PeerGrant>(HypnosPeerConfig.namespace)
    private let lock = NSLock()
    private var cachedPeers: [PairedPeer] = []

    private init() {
        reloadFromDisk()
    }

    var localDeviceID: String {
        RAVECompanionLocator.persistentDeviceID(key: HypnosPeerConfig.deviceIDKey)
    }

    func peers() -> [PairedPeer] {
        lock.withLock { cachedPeers }
    }

    func peer(id: String) -> PairedPeer? {
        lock.withLock { cachedPeers.first { $0.id == id } }
    }

    func outboundToken(for peer: PairedPeer) -> String? {
        KeychainStore.string(forDynamicAccount: peer.outboundTokenAccount)
    }

    func inboundToken(for peer: PairedPeer) -> String? {
        KeychainStore.string(forDynamicAccount: peer.inboundTokenAccount)
    }

    /// Saves or updates a peer, optionally writing its outbound and/or inbound tokens, and refreshes the keyring.
    @discardableResult
    func upsert(_ peer: PairedPeer, outboundToken: String? = nil, inboundToken: String? = nil) -> [PairedPeer] {
        if let outboundToken, !outboundToken.isEmpty {
            KeychainStore.set(outboundToken, forDynamicAccount: peer.outboundTokenAccount)
        }
        if let inboundToken, !inboundToken.isEmpty {
            KeychainStore.set(inboundToken, forDynamicAccount: peer.inboundTokenAccount)
        }
        let updated: [PairedPeer] = lock.withLock {
            if let idx = cachedPeers.firstIndex(where: { $0.id == peer.id }) {
                cachedPeers[idx] = peer
            } else {
                cachedPeers.append(peer)
            }
            persistLocked()
            return cachedPeers
        }
        rebuildKeyring()
        return updated
    }

    func update(id: String, _ mutate: (inout PairedPeer) -> Void) -> [PairedPeer] {
        let updated: [PairedPeer] = lock.withLock {
            guard let idx = cachedPeers.firstIndex(where: { $0.id == id }) else { return cachedPeers }
            mutate(&cachedPeers[idx])
            persistLocked()
            return cachedPeers
        }
        rebuildKeyring()
        return updated
    }

    @discardableResult
    func remove(id: String) -> [PairedPeer] {
        let removed: PairedPeer? = lock.withLock {
            guard let idx = cachedPeers.firstIndex(where: { $0.id == id }) else { return nil }
            let peer = cachedPeers.remove(at: idx)
            persistLocked()
            return peer
        }
        if let removed {
            KeychainStore.removeDynamicAccount(removed.outboundTokenAccount)
            KeychainStore.removeDynamicAccount(removed.inboundTokenAccount)
        }
        rebuildKeyring()
        return peers()
    }

    func reloadFromDisk() {
        let loaded: [PairedPeer]
        if let data = HypnosDefaults.store.data(forKey: HypnosPeerConfig.peersStorageKey),
           let decoded = try? JSONDecoder().decode([PairedPeer].self, from: data) {
            loaded = decoded
        } else {
            loaded = []
        }
        lock.withLock { cachedPeers = loaded }
        rebuildKeyring()
    }

    private func persistLocked() {
        if let data = try? JSONEncoder().encode(cachedPeers) {
            HypnosDefaults.store.set(data, forKey: HypnosPeerConfig.peersStorageKey)
            // Written through now: tvOS holds a defaults write in the process for a while, and an
            // app quit soon after pairing came back with no paired devices (tvOS simulator,
            // 2026-12-15; the phone kept its side). Pairing is rare, so the flush costs nothing.
            HypnosDefaults.store.synchronize()
        }
    }

    /// Rebuilds the TLS-PSK keyring from every peer that holds an inbound token.
    func rebuildKeyring() {
        let list = peers()
        var entries: [RAVECompanionKeyring<PeerGrant>.Entry] = []
        for peer in list {
            if let token = inboundToken(for: peer), !token.isEmpty {
                entries.append(.init(
                    credential: RAVECompanionCredential(token: token, deviceID: peer.id),
                    grants: peer.inboundGrants
                ))
            }
        }
        keyring.replace(entries)
    }

    /// All tokens that are valid for Bonjour knocks from paired peers.
    func knockTokens(for deviceID: String) -> [String] {
        guard let peer = peer(id: deviceID), let token = inboundToken(for: peer), !token.isEmpty else { return [] }
        return [token]
    }
}
