# Chatbox wireframes

## Accounts

```text
┌──────────────────────────────┐
│ Chatbox                      │
│ Sign in · Create account     │
│                              │
│ Username  [                 ]│
│ Password  [                 ]│
│           [ Continue ]       │
│                              │
│          Try demo            │
└──────────────────────────────┘
```

Successful authentication takes the user to Chats. Account settings show the signed-in username and a sign-out action. Field and server errors appear near the form.

## Chats and recipient selection

```text
┌──────────────────────────────┐  ┌──────────────────────────────┐
│ Chats               [+] [○] │  │ Cancel       New conversation│
│                              │  │ [ Direct message | Group ]   │
│ DIRECT MESSAGES              │  │                              │
│ ○ @jules                   › │  │ Group name (group only)       │
│                              │  │ Username [             ] Find│
│ GROUP CHATS                  │  │ Result   @jules       [ Add ]│
│ ○ Weekend study group      › │  │ Selected  @jules   @avery     │
│                              │  │                              │
│  Chats ●           Servers   │  │               [ Open / Create]│
└──────────────────────────────┘  └──────────────────────────────┘
```

Direct messages accept one recipient. Group creation accepts two or more. Starting a DM with an existing recipient opens the existing conversation.

## Servers and channels

```text
┌──────────────────────────────┐  ┌──────────────────────────────┐
│ Servers              [+]    │  │ ‹ Servers     Campus Makers  │
│                              │  │ Invite code          [Copy]  │
│   ○ Campus Makers          › │  │                              │
│                              │  │ TEXT CHANNELS               +│
│ + opens Create / Join        │  │ # general                   › │
│   Create uses server name.   │  │ # project-help              › │
│   Join uses invite code.     │  │                              │
│                              │  │                              │
│   Chats          Servers ●   │  │                              │
└──────────────────────────────┘  └──────────────────────────────┘
```

Creating a server opens its channel list with `general` available. The server owner can copy the join code and add channels from the same screen.

## Messages

```text
┌──────────────────────────────┐
│ ‹ Chats        @jules        │
│        [ Earlier messages ]  │
│ @jules · 4:12 PM             │
│ Can we meet after class?     │
│                              │
│                 You · 4:13 PM│
│                     Works!   │
│                              │
│ [ Message              ] [↑] │
└──────────────────────────────┘
```

DMs, groups, and channels share this thread layout. It scrolls to the newest messages on first load, refreshes while open, and offers older history when available. The composer keeps its draft if sending fails.
