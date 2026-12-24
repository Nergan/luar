# Luar

[English](README.md) · [Русский](README.ru.md)

Luar is a messenger that spends a one-time pad. Two phones meet in person over Bluetooth. One sends a request, the other accepts, and both keep the same stock of bytes, called Luarzinho. A note, a photo, a video, a voice message, a circle, or a file spends those bytes once. Before a send, the app shows how much will go.

The mailbox is a Cloudflare Worker at <https://luar.makarka7923.workers.dev>. It keeps a sealed envelope and deletes the envelope when the other phone picks the note up. The text stays on the phones.

## Meeting

One phone picks the other from the nearby list. The other accepts or declines. Both then choose the same amount on a shared slider. The smaller phone sets the ceiling, and Luar still leaves some free space. The phone that sent the request builds the pad from the phone's random generator and sends those bytes to the other phone over Bluetooth. The chat opens only after both phones have the same bytes. A request by itself does not create a chat.

After that they can write notes and send photos, videos, voice messages, circles, and files. The stock is the unused Luarzinho left on both phones, counted one byte at a time and shown with spaces between thousands, in the chat and in the list. Sending spends those bytes, and the other phone erases the same bytes when the note arrives, so both phones then show the same remainder. The stock bar names the cost in Luarzinho before a note goes out. A note says sending as soon as you send it, and not delivered if the mailbox refuses it. The cost sits beside that status, and Cancel stops a note that has not arrived. Those bytes stay spent. It says sent once the other phone has it, and seen once that phone opens the chat. The list shows the same status. Hold the row a note sits on to select it. Selected notes can be deleted on both phones, copied when they have text, saved when they have attachments, or forwarded as one nested note. A forward can go to several chats, and each chat can send it as if it were written here. Several photos, videos, voice messages, circles, and files can be attached at once or one after another, dragged into order, and they travel with the text as one message. The cost sits under the remaining stock as costs N. Several pictures in one message sit in a tile. A tap opens a picture, a video, or a circle full screen, shows who sent it and when, and another tap hides those labels and the phone status bar. Voice messages and audio files show a track that can be dragged. A circle in the chat has a round track. The paperclip also records a voice message or a circle. Deleting a chat removes it here and tells the other phone. If that chat is open on the other phone, it says the chat was deleted and can no longer send; leaving it removes it from the list. If it is not open, the list row says the other phone deleted it, and a tap removes it. The chat list shows a dot when the other phone has opened Luar recently. A new name rides along with the next note. The last whole block on each side stays for text, so pictures leave that block alone. Phones on Android 11 and older also need location permission for the Bluetooth search. Luar does not read where the phone is. Declining a Bluetooth request returns to the nearby list.

The Bluetooth mark in a chat looks for that chat's other phone and adds luarzinho. The amount already kept stays, and the meeting only adds more. A new meeting from the chat list does not open a second chat with the same phone. The chat title opens attachments and search. The chat list can search by the current name and by note text.

## On the phone

The screens are in English, and system text is lowercase. The package is an apk for ARM phones on Android 7 or newer. Download it from the [releases](https://github.com/Nergan/luar/releases). The app watches those releases and, when a newer apk is there, offers to download it and open the Android installer. The signing key stays the same, so the system installs the update over the copy you already have.

The notification "Luar is active" turns off from the shade with Turn off, or from the switch in Settings. While that switch is off, background mailbox checks stay off.

## Workflows

A push of `main` on GitHub starts:

- `Tests` runs the Rust core tests, the mailbox tests and typecheck, then `flutter test` and `flutter analyze`.
- `Android release` builds a signed apk when `app/` or `core/` changed, and attaches it to the release named from the version in `app/pubspec.yaml`. A commit that only edits that workflow file does not rebuild the package. Start the workflow by hand for that.
- `Deploy mailbox` runs when `worker/` changes. The repository secret `CLOUDFLARE_EDIT_TOKEN` is passed as `CLOUDFLARE_API_TOKEN`. The Worker secrets `MONGO_USER`, `MONGO_PASS`, and `MONGO_HOST` live in Wrangler, outside git.
- `Sync to GitLab` mirrors the repository to <https://gitlab.com/naragan/luar> with `GITLAB_TOKEN`.
- `Sync to Codeberg` mirrors it to <https://codeberg.org/nargan/luar> with `CODEBERG_TOKEN`.
- `Sync to Tangled` mirrors it to <https://tangled.org/nargan.tngl.sh/luar> with `TANGLED_APP_PASSWORD` and `TANGLED_SSH_KEY`.

`Sync to Gitea` is switched off.

The signing key is the repository secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`.

## Local checks

The core is Rust, the screen is Flutter 3.50.3, and the mailbox is the Worker in `worker/`. The mailbox address is written in `core/src/server.txt` and is compiled into the library.

```
cargo test --manifest-path core/Cargo.toml
```

```
cd worker
npm ci
npm test
npm run check
```

```
cd app
flutter test
```

## Later

The vault from the specification comes after this version. A Bluetooth meeting takes the pad from the phone's random generator. A meeting through the on-screen code still mixes in a camera frame and the motion sensor. The pad file and the state file are both sealed with the phone key. The screen talks to its own library, `libluar_core.so`.

## License

[Mozilla Public License 2.0](LICENSE).
