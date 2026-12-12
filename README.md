# Chatbox

Chatbox is a CSC 660/680 final project. It gives student clubs and project teams one place to coordinate privately, hold small group conversations, and keep longer-running topics in server channels. The native SwiftUI interface has separate Chats and Servers tabs so people can get directly to the conversation they need.

## Milestone 1 · Proposal

### Must-have features

- User is able to create an account with a unique username, sign in again, and sign out.
- Users are able to find a person by username and send them a direct message. Starting the same DM twice opens its existing history.
- Users are able to create a named private group chat with selected users.
- Users are able to create a private server with a default channel, share a join code, and create named text channels as the owner.
- Users can read persistent text history, send messages, and pick up messages from another account while a conversation is open. Only members can read or write messages in their conversations and channels.

Implemented after the MVP baseline: authenticated local attachments for JPEG, PNG, HEIC, HEIF, and PDF files. Remaining nice-to-haves include reactions, push notifications, voice, and additional server roles.

The [wireframes](docs/wireframes.md) cover the main conversation loop and the other must-have screens.

## Milestone 2 · Prototype and estimates

The must-have list above is the prototype baseline. Prototype review should cover sign-in, the inbox, a thread with a composer, group creation, and the server/channel flow. The app’s demo mode uses sample data for this review.

| Feature                                             | Owner               | Estimated hours |
| --------------------------------------------------- | ------------------- | --------------: |
| Proposal, wireframes, and SwiftUI prototype         | Project student     |               6 |
| Account and session flows                           | Project student     |               6 |
| Username lookup, DMs, and group chats               | Project student     |               8 |
| Servers, join codes, and channel ownership          | Project student     |               8 |
| Persistent message history, sending, and refresh    | Project student     |               8 |
| Two-account verification, demo, and submission prep | Project student     |               6 |
| **Total**                                           | **Project student** |          **42** |

## Milestone 3 · Submission checks

- [ ] Demonstrate the full two-account walkthrough in an iOS simulator.
- [ ] Review the implementation, update the contribution record, and commit any final changes.
- [ ] If working in a team, confirm contributions are comparable in difficulty and scope.
- [ ] Verify the GitHub link and submit on iLearn by the last day of instruction.

## Run the backend

Install Node.js 24 or later. From the repository root, run the server in its own terminal. It listens on `127.0.0.1:8080`, saves accounts, membership, messages, and attachment metadata in `backend/data/chatbox.sqlite`, and stores attachment bytes under `backend/data/blobs`. There are no npm packages to install.

```sh
node backend/server.mjs
```

Set `CHATBOX_DB` to choose the SQLite file and `CHATBOX_BLOB_DIR` to choose the local attachment directory. Keep both locations on persistent storage and back them up together. Attachments are authenticated through the API rather than exposed as static files; JPEG, PNG, HEIC, HEIF, and PDF uploads are accepted up to 10 MB each.

Run the API regression checks with `node --test backend/server.test.mjs`. They exercise session invalidation, membership, concurrent DM creation, message retries, history paging, and authenticated attachment persistence after a database restart. To use a disposable database for a demo, set `CHATBOX_DB` to `:memory:` before starting the backend. Use test credentials for the local HTTP demo.

## Build and deploy from Linux

With Swift, `xtool`, and the Darwin SDK configured on your laptop, run these commands from the repository root. Connect and unlock your iPhone before running the USB deployment command.

```sh
cd ios
xtool dev build
xtool dev run --usb
```

For a fresh signing setup, run `xtool auth` in your local terminal first. Use **Try demo** to check the UI offline. For live chat, run the backend with `CHATBOX_HOST` set to the Linux laptop’s private network address, then enter `http://<laptop-address>:8080` under **Server address** on the iPhone. [xtool Linux setup](https://xtool.sh/documentation/xtool/installation-linux/)

## Run and verify on Windows

Use the [official Swift for Windows installer](https://www.swift.org/install/windows/). On this development machine, Swift 6.4.3 uses the existing Visual Studio 2022 Community C++ x64 tools and Windows SDK 10.0.22621.0. Python 3.10 was also installed for the documented debugger prerequisite. Open a fresh **x64 Native Tools Command Prompt for VS 2022**, move to the repository root, and run these commands with the backend running in another terminal.

```bat
swift --version
swift build
swift run chatbox-smoke http://127.0.0.1:8080
```

The smoke executable creates three synthetic accounts with unique usernames and verifies real requests through the same Swift API client that the iPhone app uses. Point it at an in-memory backend to discard its generated data when you stop the server. Attachment uploads require file-backed storage, so use the default database or set both `CHATBOX_DB` and `CHATBOX_BLOB_DIR` when testing them. Windows runs the backend and the shared Swift package. The native SwiftUI interface runs on an iPhone or in [the iOS Simulator on macOS](https://developer.apple.com/xcode/system-requirements/).

To build, sign, and install Chatbox on a physical iPhone from Windows, follow the [WSL and USB device guide](docs/iphone-on-windows.md).

## Run the iPhone app

1. On a Mac, start the backend from this directory. Open `Chatbox.xcodeproj` with Xcode 16 or newer.
2. Select the shared **Chatbox** scheme, choose an iPhone simulator with iOS 17 or later, and select **Run**. The simulator uses `http://localhost:8080`, so run the backend on the same Mac for the walkthrough.
3. Use **Try demo** to explore sample chats, a group, and a server without the backend. Demo changes last for that session. Try looking up `jules`, `avery`, or `rowan`, or join the sample Robotics Club using `B017CAFE12345678`.

The GitHub Actions workflow builds the iPhone simulator target on a macOS runner after a push. The simulator UI walkthrough below still needs to be performed.

### Two-account walkthrough

1. On one simulator, create `casey_dev`. On a second simulator, create `jules_dev`. Create `avery_dev` to meet the group chat’s two-recipient minimum, then leave the two simulators signed in as Casey and Jules.
2. As Casey, choose **New conversation**, look up `jules_dev`, select the recipient, and send a direct message. As Jules, refresh Chats to find the DM. Open it and reply. Leave the thread open as Casey and confirm the reply appears within a few seconds.
3. As Casey, create a group called **Study team** with Jules and Avery. Send a message. As Jules, refresh Chats and check the group’s history.
4. As Casey, create a server called **Campus Makers**. Share its join code from the server’s channel list and create `project-help`. As Jules, join with the code, open the channel, and send a message. Check that Casey receives it and that Jules sees no channel creation action.
5. Stop and restart the backend with its default disk database. Reopen the app and confirm messages are still present. Sign out and sign in again to check account restoration.

## Attribution

The design and sample conversations were created for this project. The app uses Apple’s SwiftUI, Foundation, Security, and SF Symbols. The server uses Node.js’s built-in SQLite module. There are no external SPM or npm dependencies. Codex assisted with project scaffolding and implementation.
