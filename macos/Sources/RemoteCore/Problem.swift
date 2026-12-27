import Foundation

/// What can go wrong between this Mac and another computer, each with a text for people.
public enum Problem: LocalizedError, Equatable, Sendable {
    case otherCertificate, notReached, localNetworkRefused
    case tokenRefused, wrongCode, codeExpired, tooManyTries, notHomeNetwork, busy, noScreenPermission
    /// The other side did not prove that it knows the code.
    case notProven
    /// Something answered, but not in the way Novrin Remote does.
    case badAnswer
    /// The other side says that something went wrong there, perhaps with its own words.
    case hostTrouble(String?)
    case badAddress, badCode, badMAC
    /// About the meeting point: it does not answer, wants another key, is not an address, is not known, has nobody with this code; and a code that is too short for it.
    case meetingAway, meetingRefused, badMeetingPoint, noMeetingPoint, nobodyThere, shortCode
    case keychain, notSaved, certificate, portTaken, cannotListen, tooLong, notAllowed

    init(code: String, words: String?) {
        self = switch code {
        case "unauthorized": .tokenRefused
        case "wrong_code": .wrongCode
        case "code_expired": .codeExpired
        case "too_many_tries": .tooManyTries
        case "not_home_network": .notHomeNetwork
        case "busy": .busy
        case "no_screen_permission": .noScreenPermission
        default: .hostTrouble(words.map { String($0.prefix(200)) })
        }
    }

    public var text: String {
        switch self {
        case .otherCertificate: "This is not the computer you paired with. Nothing was sent to it."
        case .notReached: "The computer does not answer. Is it on, does it let your devices see it, and is this Mac on the same network or VPN? From other places, Connect from anywhere has to be on there."
        case .localNetworkRefused: "macOS does not let Novrin Remote use your local network. Allow it in System Settings, Privacy & Security, Local Network."
        case .tokenRefused: "That computer no longer knows this Mac. Pair again."
        case .wrongCode: "The code is not right."
        case .codeExpired: "The code is too old or was already used. Make a new one on that computer."
        case .tooManyTries: "Too many wrong tries. Make a new code on that computer."
        case .notHomeNetwork: "That computer only answers on the home network or its VPN."
        case .busy: "Another device is connected to that computer."
        case .noScreenPermission: "That computer may not record its screen yet. Allow it there in System Settings."
        case .notProven: "What answered does not know the code, so it may not be your computer. Nothing was saved."
        case .badAnswer: "Something answered, but not like Novrin Remote."
        case .hostTrouble(let words): words.map { "That computer has a problem: \($0)" } ?? "That computer has a problem."
        case .badAddress: "This is not an address. It looks like 192.168.1.10 or computer.local."
        case .badCode: "A code has 10 or 16 letters and numbers, such as ABCDE-FGHJK."
        case .meetingAway: "The meeting point does not answer. Is this computer on the internet?"
        case .meetingRefused: "The meeting point does not let this Mac in. Look at its address and the key behind it."
        case .badMeetingPoint: "This is not the address of a meeting point. It looks like wss://meet.example.org."
        case .noMeetingPoint: "Type the address of the meeting point first, the same as on the other computer."
        case .nobodyThere: "No computer shows this code now. Look at the code again, and whether both computers use the same meeting point."
        case .shortCode: "This code works only together with the address. For a code that is enough alone, turn on Connect from anywhere on that computer and make a new one."
        case .badMAC: "This is not a hardware address. It looks like aa:bb:cc:dd:ee:ff."
        case .keychain: "The Keychain did not let Novrin Remote keep or read its key for this computer."
        case .notSaved: "The changes could not be saved on this Mac."
        case .certificate: "The certificate of this Mac could not be made."
        case .portTaken: "This Mac cannot listen: another program already uses the port."
        case .cannotListen: "This Mac cannot listen for your devices at the moment. Novrin Remote tries again by itself."
        case .tooLong: "This text is too long to send."
        case .notAllowed: "This device does not have the right to do that."
        }
    }
    public var errorDescription: String? { text }
}
