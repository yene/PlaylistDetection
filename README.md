# Playlist Detection
App uses Shazam provided built-in to continously detect playing songs and keeps a history.
User can change input device.
User can export the songs as JSON or CSV.

# Getting Started
- Requires an apple account, app registered with Shazam added
- brew install swiftformat; swiftformat .

# Steps for AI
1. get basic shazam detection working
1. list detction history
1. allow user change audio input
1. export history as json, csv
1. export history for spotify to consume? how?

# learnings
- I shuold have configured the project settings stuff, and just leave the coding part to AI
- If a song is detected again, you may want to stop the recording, this means the playlist did loop
- isrc property is used to bridge song to other service playlist (spotify urls have the format open.spotify.com/track/12345)

# funny
The Swift documentation for SHError did not display the rawCode int (because it is bridged to objc I think), so claude wrote an mini script to get it.
swift -e 'import ShazamKit
let codes: [SHError.Code] = [.invalidAudioFormat, .audioDiscontinuity, .signatureInvalid, .signatureDurationInvalid, .matchAttemptFailed, .customCatalogInvalid, .customCatalogInvalidURL, .mediaLibrarySyncFailed, .internalError]
for code in codes { print("\(code.rawValue): \(code)") }'

swift -e 'import ShazamKit
let codes: [SHError.Code] = [.signatureDurationInvalid]
for code in codes { print("\(code.rawValue): \(code)") }'
