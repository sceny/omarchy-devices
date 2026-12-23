[Devices](README.md) › What's new

# What's new

Each version, newest first, grouped by what it touches. `omarchy plugin
update sceny.devices` brings the latest; each is a tag (`vX.Y.Z`) and a
GitHub release with these notes.

## Unreleased

### Changes

- CI: the review-loop checks (counting-review, review-on-head), the failure-notice bot, the release hold and the drift check against the retired twin repository are gone; public-text runs on pull requests and pushes to `develop` only, and dependency bumps for the actions come monthly.
- README: Devices stands as its own product; the line inviting readers to another Sceny app is gone.
- [#727](https://github.com/sceny/omarchy-devices/issues/727), [#761](https://github.com/sceny/omarchy-devices/issues/761) Keys overlay: the keys of the page you are on, on a card floating over the page inside the panel, as Omarchy's own sheet floats over its app, drawn as its shortcut sheets: a title with how it closes, each group's name in muted capitals, each description on the left and its keys as bordered caps on the right, "/" between alternatives, at the body size. The page stays where it is, dimmed around and under the card, and the panel keeps its size; the card and the dimming are Omarchy's own, so an opaque, see-through or glossy theme shows on them as on Omarchy's sheets. Only one group is open, the page's own when it opens; `Shift+J` / `Shift+K`, the arrows or a click on a name opens another and folds the one before. While it shows, the page's own keys wait; `?`, Esc or a click beside the card closes it. The groups' summaries and *Open* (`Shift+O`) are gone.

### Security

- Copy code marks the sign-in code it copies as sensitive (`wl-copy --sensitive`, the hint a password manager gives), so Omarchy's clipboard history does not keep it on disk. The contact name copied for the contacts app's search is marked the same way. A copy you make yourself (a message, a contact detail, a selection) stays an ordinary copy.
- [#768](https://github.com/sceny/omarchy-devices/issues/768) A copy out of a device's storage (Save to Pictures, opening or copying a gallery item) reads only inside that device's own mounted storage, and nothing when it is not mounted. Save copies at most 4 GB per file and the opened copies at most 2 GB, refused while reading; a copy that fails part way leaves nothing behind, and a saved file gets its name only once it is complete, with the permissions any new file of yours gets ([#771](https://github.com/sceny/omarchy-devices/issues/771)).

### Fixes

- [#737](https://github.com/sceny/omarchy-devices/issues/737) Settings: a row's description wraps to a second line instead of being cut mid-word (*For all devices*, the Apps row), and a taller row still glides to the right place when moved.
- [#733](https://github.com/sceny/omarchy-devices/issues/733) Now playing shows no card for an app's player that has no track and is not playing (the app's name twice, a play button with nothing to play). It shows as soon as the player has a track or plays.
- Pairing the screen with a QR code connects even when the phone takes a few seconds to trust this computer: the connect is made again until adb holds the phone, and a pairing that never connects says so instead of reading as done.

## 1.0.0 — 2026-12-07

### Highlights

- **The widget loads with Qt 6.12**: v0.8.5 does not load there. Qt 6.12 shows a file only the types its folder's `qmldir` lists, and ours listed only the clipboard, so the bar widget and its panel did not load; every component is listed, and a test fails when one used by name is not ([#365](https://github.com/sceny/omarchy-devices/issues/365)).
- **The panel loads on Omarchy 4.6.0**: Omarchy's new `WheelScroll` took the place of the panel's own, and the panel left the bar ([#648](https://github.com/sceny/omarchy-devices/issues/648)).
- **Copy a sign-in code**: a notification carrying a one-time code has a *Copy* button (`y`) that puts the code in the clipboard. When Android 15 hides such a text message's notification (*Sensitive notification content hidden*), the code is read from the message itself ([#577](https://github.com/sceny/omarchy-devices/issues/577)). A date's year, as in *New sign-in on 10 Nov 2025*, is not taken for a code ([#580](https://github.com/sceny/omarchy-devices/issues/580), [#616](https://github.com/sceny/omarchy-devices/issues/616), [#620](https://github.com/sceny/omarchy-devices/issues/620), [#622](https://github.com/sceny/omarchy-devices/issues/622)). A Latvian or Lithuanian message that names its code *kods* or *kodas* offers it too ([#628](https://github.com/sceny/omarchy-devices/issues/628)).
- **Wireless debugging back on from here after a restart**: when Android turns it off, *Turn it on from here* (and the problem's *Fix*) turns it on over a USB cable, or over the network when the phone still answers adb's port 5555 and trusts this computer; adb's own key check decides, and nothing is paired. On a network the phone never allowed it on, it says to allow it there; with nothing reaching the phone, to plug it in ([#590](https://github.com/sceny/omarchy-devices/issues/590)).
- **Messages and Contacts land on what you opened**: a conversation or a contact opened from a notification, the bar or the other page is selected, brought into view and marked once. A conversation has a button to its contact's card (`c`) and a card one to their newest conversation (`m`); a card shows the three latest texts with that person ([#576](https://github.com/sceny/omarchy-devices/issues/576)).
- **Back to the top in one press**: a long list scrolled away shows a floating button back to its start, or to the newest message in a conversation; it floats over the list and moves nothing ([#582](https://github.com/sceny/omarchy-devices/issues/582)).

- **A stopped KDE Connect starts by itself**: on a computer that was set up before, opening the panel while KDE Connect is not running starts it, with no *Getting this computer ready* card. The first run keeps its card, and a start that fails shows it ([#456](https://github.com/sceny/omarchy-devices/issues/456)).
- **A fix that needs nothing from you runs by itself**: a dead storage mount, notifications that stopped arriving, a lost link and a lost mesh address are put right when the panel sees them, with no *Fix* card, dot or count while it works; the card shows, once, only if the problem is still there afterwards. Anything that needs your password or a change on the phone stays a click ([#454](https://github.com/sceny/omarchy-devices/issues/454)).
- **A dropped device comes back without opening the panel**: a paired device that stops answering is looked for in the background, after a short grace and then with a growing delay up to one search every ten minutes, so the bar shows it connected again without a click; opening the panel was the only thing that did it ([#438](https://github.com/sceny/omarchy-devices/issues/438)).
- **A notification's buttons show with released KDE Connect**: *Mark as read*, *Archive* and the phone's other buttons were missing on every notification, because released KDE Connect does not list them. The plugin now reads them from the notice KDE Connect posts on this computer for each phone notification and sends them back when one is pressed. A notification already on the phone when it connected, or one that arrives silent, has no notice and so no buttons ([#436](https://github.com/sceny/omarchy-devices/issues/436)).
- **Reading a conversation clears its notification**: opening a text conversation in the panel (or while it is open and a new message arrives) takes that conversation's notification off the phone and the panel, using the app's own *Mark as read* when KDE Connect lists it, else a dismiss. The messages themselves stay unread on the phone until KDE Connect passes on app buttons and read state ([#437](https://github.com/sceny/omarchy-devices/issues/437), [#29](https://github.com/sceny/omarchy-devices/issues/29)).
- **Notifications stack per app and conversation**: with many notifications from one app, the panel shows the newest with a count (*3 from Calendar*) and opens the rest on a click or `l`; a chat keeps its own stack per conversation. The title's button dismisses the whole stack on the phone, and each notification's ✕ dismisses only itself ([#435](https://github.com/sceny/omarchy-devices/issues/435)).
- **Settings switches answer at once**: a feature's switch moves on the click, dims its row and shows a ring beside it while the change reaches the device, then settles on what the device reports; it took two to three seconds with the knob frozen. A change to one row no longer rebuilds every row of its group, so the knob glides and the keyboard cursor stays ([#404](https://github.com/sceny/omarchy-devices/issues/404)).
- **Send a picture from Messages**: an attach button beside the reply field attaches a picture, shown above the field until it is sent as an MMS, scaled down to fit and stripped of its location. The picture is decoded in isolation. Paste and drop are not offered, since the shell takes no part in clipboard or drag transfers ([#405](https://github.com/sceny/omarchy-devices/issues/405)).
- **The reply field grows with its text**: a text message wraps instead of scrolling sideways, Shift+Enter ends a line (Enter still sends), and the field grows line by line at the panel's own pace up to five lines, then scrolls ([#403](https://github.com/sceny/omarchy-devices/issues/403)).
- **Screen and apps options stay in reach after setup**: where the screen opens and where its sound plays are one step from the main page (right-click › *Screen and apps*, or `o` on the Screen shortcut or in Apps) and from its row among what the device shares (an arrow, or `o`) ([#402](https://github.com/sceny/omarchy-devices/issues/402)).
- **The screen can fill its window**: *Fill the window with the screen* on the Screen and apps page stretches the picture to its window, so a tile of another shape has no black bars (scrcpy's own option). It shows whenever the screen is set up, applies to the open window at once, and is off by default since a stretched picture is distorted ([#401](https://github.com/sceny/omarchy-devices/issues/401)).
- **Settings opens without a freeze**: each group of rows built a hidden row for every row of the page, about twenty times over, so opening Settings stopped the panel for most of a second; each group now builds only its own rows, and a test fails when one does not ([#389](https://github.com/sceny/omarchy-devices/issues/389)).
- **Keys is a list over the page you are on**: `?` opens every key as an
  overlay instead of a page, so a key can be tried with the list in view.
  Each group folds with a one-line summary, the one for where you are is
  unfolded, descriptions are a few words, and each group's **Open** (or
  `Shift+O`) goes to its page or section and marks it for a moment
  ([#352](https://github.com/sceny/omarchy-devices/issues/352)).
- **A feature's switch works while KDE Connect is away**: an away device's rows no longer show every feature as away with the switch gone. A feature you turned off shows as off, the switch of one that is on turns it off, and a missing permission is allowed over the screen link when it reaches the device ([#373](https://github.com/sceny/omarchy-devices/issues/373)).
- **Dismissing the last notification no longer makes the section vanish**: the rows fade, the section folds closed, and only then is it gone, at the panel's own pace, as the Gallery does.
- **The All apps tile is laid out in its place**: coming back to the main page, the tile first showed at the end of the first PINNED row and glided to its place once the apps arrived; it now glides only when a pin or an unpin of yours moves it ([#369](https://github.com/sceny/omarchy-devices/issues/369)).
- **Saving a nickname with Enter keeps the keys working**: the field is left before the row is rebuilt by the new name, so the page no longer logs an error and stops answering its keys ([#214](https://github.com/sceny/omarchy-devices/issues/214)).
- **Notification access reads as allowed right after the grant**: Android lists the listener a moment after it is enabled, so the grant is read back a few times before it is called not allowed ([#188](https://github.com/sceny/omarchy-devices/issues/188)).
- **A closed screen leaves no log behind**: closing a screen with no watcher running left its filtered scrcpy log in the runtime folder; the close now removes it ([#292](https://github.com/sceny/omarchy-devices/issues/292)).
- **Notifications asks for access on a new pairing**: the permissions are read once the screen state is known, and a fresh pairing had none until the Screen page was opened; the panel now reads it when it opens ([#200](https://github.com/sceny/omarchy-devices/issues/200)).
- **Unpairing closes the device's pages**: the From anywhere and the Screen and apps page of a device that was just unpaired stayed open on nothing; the panel now goes back to where the device's page was ([#260](https://github.com/sceny/omarchy-devices/issues/260)).
- **A closed panel gives the keyboard back to its keys**: a text field that held the keyboard when the panel closed still held it when the panel opened again, so the keys did nothing until a click ([#285](https://github.com/sceny/omarchy-devices/issues/285)).
- **Turning Gallery on gets storage access too**: the switch turned on from off set up the plugin's own step only; it now runs the package and the permission as well, and says what is left for you ([#189](https://github.com/sceny/omarchy-devices/issues/189)).
- **No error in the log at startup**: the panel read a device's app windows before its app list existed; it now waits for the list ([#199](https://github.com/sceny/omarchy-devices/issues/199)).
- **A conversation loads whole when a message arrives as it opens**: a live
  message for the open conversation moved the loaded count on before the
  history page came, and the page was then taken for another request and
  dropped, leaving only the newest message until the conversation was left
  and opened again. The page is now matched with what was asked.
- **Dismiss all says one thing when some stay**: when the phone ignored
  several notifications, each row raised its own "did not dismiss it" line;
  the press now says once how many stayed, and a single row's X keeps its
  own line ([#287](https://github.com/sceny/omarchy-devices/issues/287)).
- **A message notification opens its own conversation**: a sender whose
  name this computer does not know ("Name (Alert)"), or a short code that
  sits inside a longer number, could open another conversation, or the one
  left open before. The notification now finds its conversation by name,
  then by the exact number, then by the message itself, and opens none when
  it cannot tell: the list, searched for the sender.
- **The call button in a conversation shows only for a number you can
  dial**: a service's short code or a sender's name no longer gets one
  ([#335](https://github.com/sceny/omarchy-devices/issues/335)).
- **A media session is not a notification**: when KDE Connect does not
  export an app's player, its playback notification (Previous, Play, Next,
  not dismissable) showed in Notifications with no Now playing beside it.
  It is hidden by its shape, as the phone keeps it in its media area
  ([#350](https://github.com/sceny/omarchy-devices/issues/350)).
- **Passwords never leave with your own auto-share**: when you turned
  automatic sharing on for a device in KDE Connect, the copies a password
  manager marks still went to it. The plugin now also writes
  `sendPassword=false` when you set none, and keeps a `sendPassword=true`
  you wrote ([#286](https://github.com/sceny/omarchy-devices/issues/286)).
- **A call pauses every local player but the phone's**: the skip matched
  `kdeconnect` anywhere in a player's name, so a local app whose name merely
  contained it kept playing during a call. It now matches the phone players'
  exported prefix only
  ([#267](https://github.com/sceny/omarchy-devices/issues/267)).
- **Nothing scripted focuses a text field**: the scripted press of the Send
  text shortcut, the Nickname and From anywhere address rows, and a call
  card's Text back each put the cursor in a field; now only your own click
  or Enter does. A new check follows every IPC function through what it
  calls and fails on a focus without that gate
  ([#308](https://github.com/sceny/omarchy-devices/issues/308)).
- **The Contacts and Messages pages keep their key hints in view**: with
  the ask or a problem line above the page, it now takes the card's
  remaining height instead of a fixed 600 px, so the hints show on a 720 px
  screen without scrolling
  ([#332](https://github.com/sceny/omarchy-devices/issues/332),
  [#339](https://github.com/sceny/omarchy-devices/issues/339)).
- **The keyboard cursor reaches Unpair, Reset shortcuts and a pairing
  request**: in a device's Settings and in *For all devices*, `j` on the last
  row now shows the cursor there and scrolls the page to it
  ([#324](https://github.com/sceny/omarchy-devices/issues/324)).
- **The keyboard reaches the last row with the pointer at rest**: on the
  main page, Settings and All apps, a page that scrolled under a still
  pointer let the row beneath it take the cursor, so `j` looped among the
  upper rows and never reached Keys. A hover now moves the cursor only when
  the pointer moves ([#254](https://github.com/sceny/omarchy-devices/issues/254)).
- **New message suggestions follow the pointer, not the list**: typing a
  name changes the suggestions under a still pointer, and the row beneath it
  no longer takes the cursor from the keys. The check that guards every
  hover now reads every QML file and handlers of any layout
  ([#325](https://github.com/sceny/omarchy-devices/issues/325)).
- **A resting pointer never takes the cursor in Messages or Contacts**,
  whatever it touched last: the lists now read the panel's one pointer
  position instead of keeping their own
  ([#327](https://github.com/sceny/omarchy-devices/issues/327)).
- **A resting pointer never takes the cursor on the main page or in
  Settings either**: a pointer move over a header or a gap was kept until
  the next row asked, so a fold that moved content under a still pointer
  let that row take the cursor. A hover now runs only when the very event
  that brought it is a move
  ([#330](https://github.com/sceny/omarchy-devices/issues/330)).
- **Calls here** ([#59](https://github.com/sceny/omarchy-devices/issues/59)):
  answer and make calls with the audio on this computer, over Bluetooth. The
  card follows a call to its end: microphone, keypad, volume, a second call
  held or joined, music here paused meanwhile. Call back, or call from a
  conversation.
- **Contacts**: the phone's address book in the panel, two panes like
  Messages: a searchable list with each person's photo, and the full card.
  *Message* starts a text, *Call* opens the dialer on the phone, an email, an
  address and a website open in their app. Texts take their names from the
  same cards.
- **From anywhere**: the phone in the panel away from home, through Tailscale
  or NordVPN Meshnet, or an address you type. Its page says how it is
  connected now.
- **Sound, per window** ([#129](https://github.com/sceny/omarchy-devices/issues/129)):
  an open app and the Screen shortcut say where their sound plays (Here, On
  the phone, Both), with its volume here.
- **Setup that gets out of the way**: Settings shows no plumbing. With one
  device it is that device's page: what it shares with this computer, a
  switch each. What a feature needs is asked where you use it. The first run
  is one card: one password installs everything, starts KDE Connect and goes
  on to Add a device.
- **One card for a problem, and it closes**: whatever failed shows in one
  place under the device header (*Fix*, *Details*, *Fix with AI*), ✕ folds it
  away until something new breaks, and a red dot stays on the gear, section,
  shortcut and page it affects.
- **Back goes where you came from**: the pages form one stack. Esc and the
  back arrow return to the page you left, and a **Home** button (`0`) goes to
  the main page from two pages deep.
- **The panel opens at once**: a click on the chip draws the main page on the
  first frame, with no wait.
- **Private text stays private**: call numbers, keypad tones and contact
  searches no longer go on a command line, and Fix with AI names a device by
  its kind and quotes every detail as data.
- **A hidden test rig** (`dev/rig`): a second shell and a small Android
  emulator paired to a private KDE Connect, so changes are tried without
  touching the desktop or a real phone
  ([development](docs/internals/development.md#the-test-rig)).
- **Contacts asks for contacts, Messages does not**: the permission to read
  contacts is asked on the Contacts page, with *Allow* when the plugin can
  grant it, instead of on the Messages page where texts were the errand.
  Messages is whole with numbers instead of names; if contacts worked and
  stopped, both pages still show that problem. Searching a new message by
  name offers the same *Allow*. A Contacts page with the permission given and
  no cards says so (*No contacts on Pixel 8 yet*) (#272).
- **The on-screen display names nothing a device sent**: with no panel
  open, a result shows in Omarchy's display, whose line any local user can
  read. It now says "Saved to Pictures", "The app is open" or "Ringing the
  device", never a received file's name, an app's label or the device's
  name; the panel's toast keeps the full text.
- **Hardening**: contact fields are capped, and the firewall rules open KDE
  Connect's ports to private ranges only.
- **A missed call offers Calls here**: while it is not set up, the missed-call
  card says *Call back from here* with **Set up**, which
  carries the steps on by itself (a password card first when root is needed,
  Omarchy's Bluetooth to pair the phone, *Connect* when it dropped). *No
  thanks* turns Calls here off. The ringing card is unchanged.
- **More hardening**: the bridge's text commands (ping, text, url, dial)
  take their text on standard input only, and refuse it on the command line.
  A file opened from a device's storage must be a regular file inside that
  storage and within the cache's size limit, and is copied in bounded steps.
  The build's checks for these are stricter, and the text field's selection
  rules are now tested by running the field. Smaller: the conversation list
  finds a thread without scanning, and an album-art decode that cannot start
  no longer holds a slot.
- **Hardening, mesh and files**: a mesh peer is remembered by its id, not its
  name; the screen's stills and the messages folder are private from the start;
  Omarchy's folder from the environment is used only when root owns it; the CI
  actions are pinned to commits and kept current. A contact's value you open
  goes on the opened program's command line, now said in the security page.
- **Dismiss all**: a button in the Notifications header, and Shift+Delete, dismiss every notification at once; the section's summary no longer jumps as it folds ([#194](https://github.com/sceny/omarchy-devices/issues/194), [#252](https://github.com/sceny/omarchy-devices/issues/252), [#246](https://github.com/sceny/omarchy-devices/issues/246)).
- **The plugin's own adb server**: adb and scrcpy talk to a server of the plugin's own, on a private socket in the runtime folder, so an adb server you run yourself is left alone and nothing listens on adb's default port ([#320](https://github.com/sceny/omarchy-devices/pull/320)).
- **A device reached only over Bluetooth counts as here for calls**: its call shows in the bar and the panel although KDE Connect is away ([#374](https://github.com/sceny/omarchy-devices/issues/374)).
- **The gallery does not retry a mount that is not one**: when KDE Connect said the storage was mounted but sshfs had failed (no FUSE device, a stale mount), the gallery read an empty folder as an empty gallery, asked again every 20 seconds and KDE Connect raised its error each time. Such a mount is now mounted again once and, if that fails, shown as a failed mount: the ten-minute wait and *Try again* apply ([#478](https://github.com/sceny/omarchy-devices/issues/478)).
- **The panel opens without a binding loop**: a loop on the setup state was logged once at every shell start; the setup handlers now run a moment later and a check fails on the line ([#479](https://github.com/sceny/omarchy-devices/issues/479)).
- **Hardening of apps, icons and attachments**: an app's package is read in bounded pieces, one app draws on one byte budget, a package that claims to be huge is refused before it is read, and an app that cannot be read safely shows no icon and is not tried again. A file opened from a message is linked in a folder of its own, with an extension from a fixed list of types, and only links the plugin made are removed. A picture is shown only from a file the plugin wrote itself ([#469](https://github.com/sceny/omarchy-devices/pull/469), [#473](https://github.com/sceny/omarchy-devices/pull/473)).
- **Hardening of what a click does**: saving a file from the device goes through the same checks as opening one and keeps its date; an address you already had in KDE Connect stays yours when the plugin records its own; the ask to the phone for every conversation is made at most once in ten minutes per device; root starts from `/usr/bin/pkexec`; the wait for a pairing ends on a clock; and the panel's commands never focus a text field when scripted ([#471](https://github.com/sceny/omarchy-devices/pull/471)).
- **A call's audio follows your click**: *Audio here* and keeping the audio on the phone are decided by your own click, and the click that brings a call's audio here is armed as soon as it is made, so a quiet stretch of the call cannot drop it ([#471](https://github.com/sceny/omarchy-devices/pull/471), [#472](https://github.com/sceny/omarchy-devices/pull/472)).
- **A quiet start**: the background watcher no longer prints a deprecation warning to the panel's error line at every start ([#474](https://github.com/sceny/omarchy-devices/pull/474)).

### Fixes

- **Notifications that stop arriving get one more step before a restart**: when listening again does not bring them back, KDE Connect's app on the phone is started again over the screen link, on a click, before *Restart the device* is asked ([#559](https://github.com/sceny/omarchy-devices/issues/559)).
- **A dead storage mount is cleared when it is mounted again**: the gallery's own fix unmounts a mount that no longer answers and reports success only when the storage answers again; otherwise the problem card shows ([#638](https://github.com/sceny/omarchy-devices/issues/638)).
- **A closed panel costs nothing**: the keyboard cursor, the placeholders and the waiting rings stopped animating only when hidden on the page, so behind a closed panel they ran every frame and kept the shell busy; they stop once the panel has closed ([#649](https://github.com/sceny/omarchy-devices/issues/649)).
- **The shell's own clipboard stall is gone with Qt 6.12.1**: Qt 6.12.1 no longer makes the shell read every new clipboard while a panel has the keyboard (omacom/omarchy#8753); measured with a clipboard owner that never finishes, the shell keeps answering on 6.12.1 and stops on 6.12.0, with the Devices panel or Omarchy's own open. The architecture record and the contributor rules say so; the plugin's own clipboard rules stay as they are.
- **A gallery file never hangs on a storage that stops answering**: opening, copying or saving a file from the phone gives up with *The device's storage does not answer* once the copy has moved nothing for 20 seconds, instead of leaving its ring spinning ([#536](https://github.com/sceny/omarchy-devices/issues/536)).
- **The reply field grows without a jump**: a new line no longer scrolls the text up ahead of the field's growing edge, which cut the first line for a moment ([#448](https://github.com/sceny/omarchy-devices/issues/448)).
- **The page menu's labels line up**: *Screen and apps* starts where the other entries do ([#555](https://github.com/sceny/omarchy-devices/issues/555)).
- **A contact's name stays off every command line**: *Find in contacts app* opens the app on its own page with the name copied for its search, instead of putting the name in the address the launcher and the browser carry ([#470](https://github.com/sceny/omarchy-devices/issues/470)).

### Issues

- [#119](https://github.com/sceny/omarchy-devices/issues/119) Networking: one reliable path to each device, at home and away
- [#8](https://github.com/sceny/omarchy-devices/issues/8) Reach devices over Tailscale or a custom address
- [#59](https://github.com/sceny/omarchy-devices/issues/59) Answer and place calls with the audio on the computer (Bluetooth hands-free)
- [#129](https://github.com/sceny/omarchy-devices/issues/129) Sound: where a device's sound plays, per window, from the plugin
- [#122](https://github.com/sceny/omarchy-devices/issues/122) Notification open: a text message opens its conversation, any other its app; the exact screen inside it needs KDE Connect's help
- [#153](https://github.com/sceny/omarchy-devices/issues/153) Problems: one fixed card that closes, red dots where the effect is, an ask on use
- [#159](https://github.com/sceny/omarchy-devices/issues/159) Settings shows "Everything works" although the rules say it shows nothing while everything works
- [#152](https://github.com/sceny/omarchy-devices/issues/152) Editing a device's page offered the Screen shortcut and the Apps section while Screen and apps was off
- [#160](https://github.com/sceny/omarchy-devices/issues/160) MessagesView: binding loop on a picture message's "picture" property
- [#171](https://github.com/sceny/omarchy-devices/issues/171) Call numbers, keypad tones and contact searches still go on the bridge's command line
- [#172](https://github.com/sceny/omarchy-devices/issues/172) Diagnostics: a failing check with three buttons cuts its name and wraps its detail
- [#175](https://github.com/sceny/omarchy-devices/issues/175) First run: KDE Connect is not started after the install, so the card never goes on to Add a device
- [#176](https://github.com/sceny/omarchy-devices/issues/176) First run: the password card shows two of the seven actions, one cut off mid-line
- [#177](https://github.com/sceny/omarchy-devices/issues/177) Gallery shows a problem on a fresh pairing, before the user has used it
- [#178](https://github.com/sceny/omarchy-devices/issues/178) Gallery keeps saying to allow storage after the plugin has granted it
- [#191](https://github.com/sceny/omarchy-devices/issues/191) Bridge `watch` leaves its `ip -o monitor address` child running when it exits
- [#77](https://github.com/sceny/omarchy-devices/issues/77) Many devices at once (epic)
- [#188](https://github.com/sceny/omarchy-devices/issues/188) Notification access: Allow reads back as not allowed right after the grant landed
- [#189](https://github.com/sceny/omarchy-devices/issues/189) Gallery switch turned on from off enables the plugin but does not grant storage; nothing says what is left
- [#194](https://github.com/sceny/omarchy-devices/issues/194) Clear all notifications
- [#199](https://github.com/sceny/omarchy-devices/issues/199) Startup: TypeError 'appWindowsOf' of null at Panel.qml allApps binding
- [#200](https://github.com/sceny/omarchy-devices/issues/200) Cold pairing: Notifications ask does not show until the device's screen state has been read
- [#201](https://github.com/sceny/omarchy-devices/issues/201) dev/soak ignores RIG_TMP_ROOT (cannot find a rig started with a custom root)
- [#203](https://github.com/sceny/omarchy-devices/issues/203) Show the panel's keyboard keys in the panel
- [#214](https://github.com/sceny/omarchy-devices/issues/214) Settings: saving a nickname with Enter logs 'root is not defined' and the page's keys stop
- [#245](https://github.com/sceny/omarchy-devices/issues/245) KDE Connect: Start fix checks the wrong daemon path
- [#246](https://github.com/sceny/omarchy-devices/issues/246) Notifications: folding moves the summary's ellipsis when the dismiss-all button hides
- [#250](https://github.com/sceny/omarchy-devices/issues/250) Keys page: a test that fails when Model.KEYS and the key handlers drift apart
- [#252](https://github.com/sceny/omarchy-devices/issues/252) Notifications: a key for dismiss all
- [#254](https://github.com/sceny/omarchy-devices/issues/254) Settings: with the pointer resting on the panel, the keys cannot reach the last rows (the cursor jumps back as the page scrolls)
- [#256](https://github.com/sceny/omarchy-devices/issues/256) Keys page: compact rows with key caps, and each control's tooltip names its key
- [#259](https://github.com/sceny/omarchy-devices/issues/259) public-text check: close three gaps and three false positives found in review of #257
- [#260](https://github.com/sceny/omarchy-devices/issues/260) Unpairing a device leaves its From anywhere or Screen and apps page open
- [#261](https://github.com/sceny/omarchy-devices/issues/261) A demoBluetooth IPC to check a broken Bluetooth in demo mode
- [#262](https://github.com/sceny/omarchy-devices/issues/262) Panel edits made in demo mode are written to the real shell.json entry
- [#264](https://github.com/sceny/omarchy-devices/issues/264) Rig: IPC hooks for the away card's Why? and a lost From anywhere address
- [#265](https://github.com/sceny/omarchy-devices/issues/265) Sandbox: harden the profile build and dev sync (low findings from #258)
- [#267](https://github.com/sceny/omarchy-devices/issues/267) Calls: the player skip for a call matches 'kdeconnect' anywhere in the bus name
- [#269](https://github.com/sceny/omarchy-devices/issues/269) Messages search: one paste right after switching from Settings inserted nothing (not reproduced)
- [#271](https://github.com/sceny/omarchy-devices/issues/271) Calls here: the missed-call card offers it while it is not set up (Call back from here)
- [#272](https://github.com/sceny/omarchy-devices/issues/272) Contacts: the Contacts page asks for contacts, Messages no longer does
- [#273](https://github.com/sceny/omarchy-devices/issues/273) Public-text rules: three narrow residual gaps after #266
- [#276](https://github.com/sceny/omarchy-devices/issues/276) Public-text check: a sentence with an exempting word still hides a leak in the same sentence
- [#282](https://github.com/sceny/omarchy-devices/issues/282) MessagesView: binding loop at line 1203 when a conversation opens (still on 0.8.3 to 0.8.5)
- [#285](https://github.com/sceny/omarchy-devices/issues/285) Panel: keyboard focus goes to keyCatcher when the panel closes
- [#286](https://github.com/sceny/omarchy-devices/issues/286) Clipboard: a user's own autoShare=true still sends passwords (write sendPassword=false when absent)
- [#287](https://github.com/sceny/omarchy-devices/issues/287) Notifications: dismiss all raises one failure toast per row
- [#288](https://github.com/sceny/omarchy-devices/issues/288) Rig check devices-screen-window: no scrcpy window within 30 s on a cold emulator (flake)
- [#289](https://github.com/sceny/omarchy-devices/issues/289) Sandbox: two commands on one store collide (verify-clean fails on the other's live container)
- [#290](https://github.com/sceny/omarchy-devices/issues/290) Sandbox: run_cleanup is not trapped on HUP, so a vanished caller can leave a container
- [#291](https://github.com/sceny/omarchy-devices/issues/291) Sandbox: hostile-test keeps its work under $TMPDIR and loses its result when the scratch directory goes
- [#292](https://github.com/sceny/omarchy-devices/issues/292) Screen: the filtered scrcpy log stays in the runtime directory after a bridge-only screen-close
- [#293](https://github.com/sceny/omarchy-devices/issues/293) Merged pull request bodies name our working setup (public-text fails on seven)
- [#295](https://github.com/sceny/omarchy-devices/issues/295) Releasing docs: say when 'Merge main into develop meanwhile' applies (squashed release)
- [#301](https://github.com/sceny/omarchy-devices/issues/301) Lints for four panel rules a reviewer checks by reading (scripted focus, Esc, motion pace, header height)
- [#302](https://github.com/sceny/omarchy-devices/issues/302) Lint: no personal data in the tree (non-555 numbers, emails, device ids)
- [#303](https://github.com/sceny/omarchy-devices/issues/303) Turn on secret scanning, push protection and Dependabot security updates
- [#304](https://github.com/sceny/omarchy-devices/issues/304) dev/release-prepare runs the freeze check and refuses a release while main is frozen
- [#305](https://github.com/sceny/omarchy-devices/issues/305) Threat model: each asset names the tests that hold it, with a meta-check
- [#306](https://github.com/sceny/omarchy-devices/issues/306) Releasing: a class is named by its mechanism first; a pass carries forward only on an identical tree
- [#308](https://github.com/sceny/omarchy-devices/issues/308) IPC pressShortcut, pressSetting and pressScreenAction can focus a text field
- [#309](https://github.com/sceny/omarchy-devices/issues/309) Review list: every line names the tests that check it; lints for logs, images, root and listeners
- [#310](https://github.com/sceny/omarchy-devices/issues/310) Tests: every QML Text and Label is plain text
- [#312](https://github.com/sceny/omarchy-devices/issues/312) CI: a test reads every workflow (triggers, token permissions, event text in run lines)
- [#314](https://github.com/sceny/omarchy-devices/issues/314) Tests: no private text in logs (QML console and the bridge's stderr)
- [#315](https://github.com/sceny/omarchy-devices/issues/315) Tests: device events at rest are coalesced under a burst
- [#316](https://github.com/sceny/omarchy-devices/issues/316) Lint: no real phone numbers or device ids in the tree
- [#317](https://github.com/sceny/omarchy-devices/issues/317) release-prepare: an urgent fix is refused when GitHub cannot be read; --check-freeze fails outside the repository
- [#324](https://github.com/sceny/omarchy-devices/issues/324) Settings: the keyboard cursor on Unpair and Reset shortcuts is not drawn and the page does not scroll to it
- [#325](https://github.com/sceny/omarchy-devices/issues/325) Hover-needs-a-pointer-move check misses block handlers and the Messages suggestions list
- [#327](https://github.com/sceny/omarchy-devices/issues/327) Messages: a resting pointer can still take the cursor once when it last moved outside the lists
- [#330](https://github.com/sceny/omarchy-devices/issues/330) Main page: a resting pointer can still take the cursor when content moves under it after it last moved over a header
- [#332](https://github.com/sceny/omarchy-devices/issues/332) Contacts: the key-hint line is below the fold on a 720 px screen while the ask shows
- [#333](https://github.com/sceny/omarchy-devices/issues/333) Demo: a contacts permission that broke, so the problem on Contacts and Messages can be seen
- [#335](https://github.com/sceny/omarchy-devices/issues/335) Messages: the header call button shows for short-code senders, which cannot be dialled
- [#339](https://github.com/sceny/omarchy-devices/issues/339) Messages: the key-hint line is cut off at the bottom when a note shows above the page
- [#344](https://github.com/sceny/omarchy-devices/issues/344) Clipboard: a failed restart after writing sendPassword=false is never retried for a device with its own auto-share
- [#350](https://github.com/sceny/omarchy-devices/issues/350) A phone's media session shows as a notification with no player in Now playing
- [#352](https://github.com/sceny/omarchy-devices/issues/352) Keys: an overlay over the current page, folding sections, short labels, and each group opens its place
- [#365](https://github.com/sceny/omarchy-devices/issues/365) Bar widget does not load with Qt 6.12: qmldir lists only Clipboard
- [#368](https://github.com/sceny/omarchy-devices/issues/368) Sandbox: verify-clean reads processes host-wide, so another store's run fails it and the lock test
- [#369](https://github.com/sceny/omarchy-devices/issues/369) Apps: the All apps tile jumps to its place after going to Messages and back
- [#373](https://github.com/sceny/omarchy-devices/issues/373) Settings: a feature's switch and its permission are blocked while KDE Connect is away, though other gateways serve them
- [#374](https://github.com/sceny/omarchy-devices/issues/374) A device reached only over Bluetooth is not counted as here
- [#376](https://github.com/sceny/omarchy-devices/issues/376) Sandbox: verify-clean process check misses a store path with regex characters and matches a sibling store
- [#379](https://github.com/sceny/omarchy-devices/issues/379) Sandbox: check verify-clean's process check against a container left in the store
- [#381](https://github.com/sceny/omarchy-devices/issues/381) Sandbox: verify-clean cannot run against a throwaway store (shared runroot)
- [#383](https://github.com/sceny/omarchy-devices/issues/383) Sandbox: a failed build leaves its build context behind (RETURN trap does not run on die)
- [#384](https://github.com/sceny/omarchy-devices/issues/384) Sandbox: hostile-test's interrupt trap does not exit, so a signal mid-run disarms the rest of the test
- [#385](https://github.com/sceny/omarchy-devices/issues/385) Sandbox: hostile-test step 16 fails while another run's session is live on the shared store
- [#389](https://github.com/sceny/omarchy-devices/issues/389) Opening Settings from the main page freezes the panel for about half a second
- [#391](https://github.com/sceny/omarchy-devices/issues/391) AppPinRow: the All apps tile's glide guard throws ReferenceError (glides is not defined), so its pinsKnown check never runs (#372)
- [#392](https://github.com/sceny/omarchy-devices/issues/392) Sandbox: hostile test step 16 does not judge the out-dir runs or the dev pull's containers
- [#393](https://github.com/sceny/omarchy-devices/issues/393) Sandbox: hostile-test --quick fails 'each is listed in SKIPPED.txt' on develop
- [#399](https://github.com/sceny/omarchy-devices/issues/399) Sandbox: hostile-test step 16 can judge a run whose listener and child are still alive
- [#400](https://github.com/sceny/omarchy-devices/issues/400) public-text: CHANGELOG.md is public release text and is not checked for task ids
- [#401](https://github.com/sceny/omarchy-devices/issues/401) Screen window: stretch the picture to fill its window
- [#402](https://github.com/sceny/omarchy-devices/issues/402) Screen and apps: its options (where it opens, its sound) cannot be found once it is set up
- [#403](https://github.com/sceny/omarchy-devices/issues/403) Messages: the composer does not grow for multi-line text
- [#404](https://github.com/sceny/omarchy-devices/issues/404) Settings switches feel heavy: the knob waits for the device and every change rebuilds the rows
- [#405](https://github.com/sceny/omarchy-devices/issues/405) Messages: send a picture from the composer
- [#425](https://github.com/sceny/omarchy-devices/issues/425) Public-text check: the decoding exemption fails the product's own decoding sentences
- [#427](https://github.com/sceny/omarchy-devices/issues/427) Sandbox: a run whose caller dies leaves its run directory, and verify-clean then fails on it
- [#435](https://github.com/sceny/omarchy-devices/issues/435) Notifications: group them per app and conversation, as Android and iOS do
- [#436](https://github.com/sceny/omarchy-devices/issues/436) Notifications: their actions do not show with released KDE Connect
- [#437](https://github.com/sceny/omarchy-devices/issues/437) Messages: reading a conversation in the panel leaves its notification on the phone and the desktop
- [#438](https://github.com/sceny/omarchy-devices/issues/438) Connection: the device drops in the background and only comes back when the panel opens
- [#443](https://github.com/sceny/omarchy-devices/issues/443) Sandbox: unit-bridge test test_a_failed_build_removes_its_context fails without .git
- [#444](https://github.com/sceny/omarchy-devices/issues/444) Sandbox: verify-clean fails on containers of other live sessions
- [#449](https://github.com/sceny/omarchy-devices/issues/449) Sandbox: refused names ending in a newline are missing from SKIPPED.txt
- [#451](https://github.com/sceny/omarchy-devices/issues/451) Background reconnect keeps searching after the network is lost (net.last is never cleared)
- [#454](https://github.com/sceny/omarchy-devices/issues/454) Problems: fixes that need no password or device change run by themselves, no Fix card
- [#456](https://github.com/sceny/omarchy-devices/issues/456) Problems: a stopped KDE Connect starts by itself on a computer that was set up before
- [#459](https://github.com/sceny/omarchy-devices/issues/459) Sandbox: hostile-test takes no store lock, so verify-clean can run between its runs
- [#460](https://github.com/sceny/omarchy-devices/issues/460) Tests: test_regression.py cannot find dev/regression in the sandbox (develop 46703e8)
- [#478](https://github.com/sceny/omarchy-devices/issues/478) Gallery: a mount that is reported up but cannot be read is retried every 20 s
- [#479](https://github.com/sceny/omarchy-devices/issues/479) Panel: binding loop on setupById at startup
- [#483](https://github.com/sceny/omarchy-devices/issues/483) public-text: a red run on develop reaches nobody ([#485](https://github.com/sceny/omarchy-devices/pull/485))
- [#281](https://github.com/sceny/omarchy-devices/issues/281) Rig: gaps hit in three regressions (screen checks without sound, cold phone pair, upgrade)
- [#300](https://github.com/sceny/omarchy-devices/issues/300) Release regression as one committed command that writes the record (dev/regression) ([#453](https://github.com/sceny/omarchy-devices/pull/453), [#464](https://github.com/sceny/omarchy-devices/pull/464))
- [#431](https://github.com/sceny/omarchy-devices/issues/431) Sandbox: a moved store's runroot is on disk, not tmpfs; check podman's reboot detection
- [#448](https://github.com/sceny/omarchy-devices/issues/448) Messages: the reply field's lines move ahead of its growing box
- [#458](https://github.com/sceny/omarchy-devices/issues/458) Sandbox: a run killed before its cleanup leaves its exited container in the store
- [#465](https://github.com/sceny/omarchy-devices/issues/465) Sandbox: the develop-image guard can read an empty origin/develop and refuse a valid run
- [#470](https://github.com/sceny/omarchy-devices/issues/470) Find in contacts app: keep the contact's name off the launcher's command line
- [#489](https://github.com/sceny/omarchy-devices/issues/489) public-text check: a push that creates a branch reports 'could not read the pull request'
- [#512](https://github.com/sceny/omarchy-devices/issues/512) AGENTS.md: record the exception to 'A device is here by any gateway' (adb matching)
- [#514](https://github.com/sceny/omarchy-devices/issues/514) Bridge: the photos mount test hangs on a mount that stops answering
- [#518](https://github.com/sceny/omarchy-devices/issues/518) Test: test_an_oversized_conversation_is_cut holds about 1.6 GB
- [#527](https://github.com/sceny/omarchy-devices/issues/527) Sandbox tests that call run need a systemctl stub: unit-bridge fails inside dev/sandbox
- [#535](https://github.com/sceny/omarchy-devices/issues/535) Rig: no verb to leave `dev/rig cold`
- [#536](https://github.com/sceny/omarchy-devices/issues/536) Bridge: the copy of a gallery or received file reads the device's mount in the bridge's own process
- [#537](https://github.com/sceny/omarchy-devices/issues/537) Changelog 1.0.0: Upgrading says USB is matched only by serial; the bridge still falls back to the device name
- [#555](https://github.com/sceny/omarchy-devices/issues/555) Menu: the Screen and apps label starts about 3 px right of the others
- [#556](https://github.com/sceny/omarchy-devices/issues/556) Sandbox: the devices image key reads the local origin/develop without fetching it
- [#557](https://github.com/sceny/omarchy-devices/issues/557) public-text: the develop push read can outrun its 5-minute timeout after a busy window
- [#559](https://github.com/sceny/omarchy-devices/issues/559) Notifications: restart KDE Connect's app on the device when listening again does not bring them back
- [#561](https://github.com/sceny/omarchy-devices/issues/561) Docs: What it cannot do is past the page's word budget
- [#562](https://github.com/sceny/omarchy-devices/issues/562) Tests: list the installed Omarchy's new text-input types in KNOWN_WRAPPERS
- [#563](https://github.com/sceny/omarchy-devices/issues/563) public-text: the stated-gap label is undocumented, and its bold form fails
- [#566](https://github.com/sceny/omarchy-devices/issues/566) public-text: the stated-gap label fails when its colon is outside the bold
- [#571](https://github.com/sceny/omarchy-devices/issues/571) dev/sandbox: a develop run compares its image with a local origin/develop it does not fetch
- [#574](https://github.com/sceny/omarchy-devices/issues/574) ADR 001: Omarchy's Qt is 6.12, not 6.11.2
- [#576](https://github.com/sceny/omarchy-devices/issues/576) Messages and Contacts: land on what was opened, highlight it, link the two, and show a contact's recent messages
- [#577](https://github.com/sceny/omarchy-devices/issues/577) Notifications: a Copy code button on a notification carrying a one-time code
- [#580](https://github.com/sceny/omarchy-devices/issues/580) Copy code: a year in a sign-in notice shows as a code
- [#582](https://github.com/sceny/omarchy-devices/issues/582) Lists: a floating button back to the top (or the newest message) when scrolled away
- [#590](https://github.com/sceny/omarchy-devices/issues/590) Screen: when Wireless debugging is off, turn it back on through an adb connection already open (TCP 5555)
- [#599](https://github.com/sceny/omarchy-devices/issues/599) AGENTS.md: adb's USB match by name is missing from the gateway exception
- [#601](https://github.com/sceny/omarchy-devices/issues/601) Rig: cold end with no pid from the bus leaves the rig half warm
- [#607](https://github.com/sceny/omarchy-devices/issues/607) Rig: a binding loop our panel causes in an Omarchy component is not counted
- [#616](https://github.com/sceny/omarchy-devices/issues/616) Copy code: a year written before a month name shows as a code
- [#620](https://github.com/sceny/omarchy-devices/issues/620) Copy code: a code from 1900 to 2099 followed by a word and a number is read as a date
- [#622](https://github.com/sceny/omarchy-devices/issues/622) Copy code: a Latvian year-first date (2025. gada 10. novembris) gives the year as a code
- [#627](https://github.com/sceny/omarchy-devices/issues/627) dev start --wait queues for a slot instead of failing at once
- [#628](https://github.com/sceny/omarchy-devices/issues/628) Copy code: Latvian kods and Lithuanian kodas are not code words
- [#632](https://github.com/sceny/omarchy-devices/issues/632) Docs: the shell's own clipboard read is gone on Qt 6.12.1 (ADR 001, AGENTS.md)
- [#633](https://github.com/sceny/omarchy-devices/issues/633) clip-check: four mouse gestures miss their targets on develop (MISSED)
- [#635](https://github.com/sceny/omarchy-devices/issues/635) clip-check: answer-time FAILs on Qt 6.12.1 (1.6–1.7 s against the 1.5 s bound)
- [#638](https://github.com/sceny/omarchy-devices/issues/638) Gallery: remount reports success but leaves a dead sshfs mount in place
- [#644](https://github.com/sceny/omarchy-devices/issues/644) CI: review-on-head's push run stays red after the review, and blocks the merge
- [#648](https://github.com/sceny/omarchy-devices/issues/648) The panel does not load on Omarchy 4.6.0: its WheelScroll is shadowed by Omarchy's
- [#649](https://github.com/sceny/omarchy-devices/issues/649) A closed panel keeps animations running every frame
- [#664](https://github.com/sceny/omarchy-devices/issues/664) Release hold: an urgent fix's back-merge that conflicts has no path while a hold is set

### Pull requests without an issue

- [#143](https://github.com/sceny/omarchy-devices/pull/143) Contacts: the phone's address book in the panel (with [#144](https://github.com/sceny/omarchy-devices/pull/144), [#145](https://github.com/sceny/omarchy-devices/pull/145), [#146](https://github.com/sceny/omarchy-devices/pull/146), [#147](https://github.com/sceny/omarchy-devices/pull/147): photos, links that open in their app, Google Contacts, round photos)
- [#148](https://github.com/sceny/omarchy-devices/pull/148) Nested navigation: Back returns to where you came from, Home from two deep
- [#149](https://github.com/sceny/omarchy-devices/pull/149) Hidden test rig with a small Android emulator: all development goes into it
- [#151](https://github.com/sceny/omarchy-devices/pull/151) The panel opens at once: draw from what is in memory
- [#142](https://github.com/sceny/omarchy-devices/pull/142) Setup that gets out of the way: asked where you use it, no plumbing in Settings
- [#164](https://github.com/sceny/omarchy-devices/pull/164) dev/loaded-code: check that the shell runs the plugin's files, not the code it read at start
- [#179](https://github.com/sceny/omarchy-devices/pull/179) Rig: a cold computer for the cold-install check
- [#185](https://github.com/sceny/omarchy-devices/pull/185) Fix with AI: fence device-supplied names and details
- [#190](https://github.com/sceny/omarchy-devices/pull/190) Albums row: its edges are two items, not a Repeater's delegates that move away
- [#192](https://github.com/sceny/omarchy-devices/pull/192) dev/soak: the 30-minute resilience soak driver and its media-player fixture
- [#150](https://github.com/sceny/omarchy-devices/pull/150), [#157](https://github.com/sceny/omarchy-devices/pull/157), [#158](https://github.com/sceny/omarchy-devices/pull/158), [#166](https://github.com/sceny/omarchy-devices/pull/166), [#167](https://github.com/sceny/omarchy-devices/pull/167), [#180](https://github.com/sceny/omarchy-devices/pull/180) Development and release docs: install follows `develop`, release procedure, security review, Contacts and Calls limits
- [#196](https://github.com/sceny/omarchy-devices/pull/196) Keys: every key the panel answers to, on its own page
- [#202](https://github.com/sceny/omarchy-devices/pull/202) Harden window launch, cap contact fields, firewall sources
- [#208](https://github.com/sceny/omarchy-devices/pull/208) CI: run the marketplace's validation and security baseline on PRs into main
- [#209](https://github.com/sceny/omarchy-devices/pull/209) dev/release-prepare: a release PR has its version on the first push
- [#210](https://github.com/sceny/omarchy-devices/pull/210) Class lints for private text on argv (C1) and the clipboard read without a paste (C2)
- [#212](https://github.com/sceny/omarchy-devices/pull/212) isPhonePlayer: anchor to KDE Connect's exact bus-name prefix
- [#216](https://github.com/sceny/omarchy-devices/pull/216) release.yml: check and publish jobs, no expression under permissions
- [#217](https://github.com/sceny/omarchy-devices/pull/217) Class lint C1: .exec( is a sink; an allowed bare name is checked where it is given a value
- [#218](https://github.com/sceny/omarchy-devices/pull/218) Releasing: the release template, the status page and the finding classes
- [#220](https://github.com/sceny/omarchy-devices/pull/220) AGENTS.md: the contributor code rule
- [#221](https://github.com/sceny/omarchy-devices/pull/221) dev/sandbox: run one exact contributor commit in a rootless podman container
- [#224](https://github.com/sceny/omarchy-devices/pull/224) docs/architecture: 001 — the shell is never a Wayland data-transfer party
- [#226](https://github.com/sceny/omarchy-devices/pull/226) Standing texts say what is: AGENTS.md and docs/internals
- [#228](https://github.com/sceny/omarchy-devices/pull/228) diagnose-panel: a KDE Connect fault is handled in the plugin
- [#229](https://github.com/sceny/omarchy-devices/pull/229) Clipboard checks: a read-only TextEdit is never given focus; clip-check tells a word from all (ADR 001)
- [#230](https://github.com/sceny/omarchy-devices/pull/230) Clipboard lint: a read-only TextEdit's id is used only for what it shows (ADR 001)
- [#231](https://github.com/sceny/omarchy-devices/pull/231) ADR 001: copy-file takes the path only; read-only text's focus rule closed (§2.2, §6)
- [#232](https://github.com/sceny/omarchy-devices/pull/232) Read-only text is a Text: the one TextEdit is PanelField's (ADR 001)
- [#233](https://github.com/sceny/omarchy-devices/pull/233) ADR 001: read-only text is a Text; the one TextEdit is PanelField's (§2.3, §3, §6)
- [#238](https://github.com/sceny/omarchy-devices/pull/238) dev/sandbox: the rig's compositor starts in the container, so hostile-test phase 14 runs
- [#239](https://github.com/sceny/omarchy-devices/pull/239) dev/sandbox: hostile-test tells the rig's own X socket from a host one
- [#240](https://github.com/sceny/omarchy-devices/pull/240) dev/sandbox dev: a session for Sceny's own tree, version pins, recordings
- [#243](https://github.com/sceny/omarchy-devices/pull/243) All development and testing in the sandbox
- [#244](https://github.com/sceny/omarchy-devices/pull/244) Sandbox docs follow-up: --session, --timeout, rig sync
- [#247](https://github.com/sceny/omarchy-devices/pull/247) Review: every non-blocking finding becomes an issue; public comments hold no run details
- [#249](https://github.com/sceny/omarchy-devices/pull/249) Review: an item not checked is checked before the merge or tracked
- [#251](https://github.com/sceny/omarchy-devices/pull/251) Keys: a test fails when Model.KEYS, the key handlers and the keyboard docs drift
- [#257](https://github.com/sceny/omarchy-devices/pull/257) CI: fail the build on public text that names our setup, leaves an item with no issue, or names another repo's issue bare
- [#258](https://github.com/sceny/omarchy-devices/pull/258) Sandbox: one image per repository on a common base; omarchy-paperclipai and dev/soak run in it
- [#263](https://github.com/sceny/omarchy-devices/pull/263) Keys page: compact rows with key caps; tooltips name their key
- [#266](https://github.com/sceny/omarchy-devices/pull/266) Public-text check: close three gaps and three false positives
- [#278](https://github.com/sceny/omarchy-devices/pull/278) Rig: IPC hooks for the away card's Why?, a lost From anywhere address and a second device away
- [#280](https://github.com/sceny/omarchy-devices/pull/280) Harden mesh peer matching, stills, cache folder and Omarchy path; pin CI actions
- [#294](https://github.com/sceny/omarchy-devices/pull/294) CHANGELOG: Unreleased holds exactly what is on develop and in no tag
- [#296](https://github.com/sceny/omarchy-devices/pull/296) Class lint: allowed parameter names are checked where they are given; no shell strings in scripts
- [#299](https://github.com/sceny/omarchy-devices/pull/299) Hardening: text commands refuse argv, bounded device-file copy, text field run in tests
- [#311](https://github.com/sceny/omarchy-devices/pull/311) Review list: every line names its tests; lints for logs, images, root and listeners
- [#318](https://github.com/sceny/omarchy-devices/pull/318) Open from the device: check the opened file's own path against the mount
- [#320](https://github.com/sceny/omarchy-devices/pull/320) Run the plugin's adb and scrcpy against its own adb server
- [#334](https://github.com/sceny/omarchy-devices/pull/334) Rig: drop show, hide and up --visible; the rig is always hidden
- [#348](https://github.com/sceny/omarchy-devices/pull/348) Messages: a message notification opens its own conversation or none
- [#349](https://github.com/sceny/omarchy-devices/pull/349) Messages: a conversation loads whole when a message arrives as it opens
- [#363](https://github.com/sceny/omarchy-devices/pull/363) dev/sandbox.d/Containerfile: bump sandbox image pins to match the host
- [#367](https://github.com/sceny/omarchy-devices/pull/367) Sandbox: install quickshell from Omarchy repository to match host
- [#370](https://github.com/sceny/omarchy-devices/pull/370) Panel: Notifications fades and folds away when the last one goes
- [#387](https://github.com/sceny/omarchy-devices/pull/387) Sandbox: hostile test stops at an interrupt and judges only its own runs
- [#388](https://github.com/sceny/omarchy-devices/pull/388) Sandbox: drop the unused [omarchy] pacman repository
- [#406](https://github.com/sceny/omarchy-devices/pull/406) Bridge: unreach clears peerKey; OMARCHY_PATH judged by realpath and every parent
- [#410](https://github.com/sceny/omarchy-devices/pull/410) Public-text check: read CHANGELOG.md for task ids and private text
- [#417](https://github.com/sceny/omarchy-devices/pull/417) Public-text check: close three residual gaps
- [#428](https://github.com/sceny/omarchy-devices/pull/428) Public-text check: decoding sentences pass the sandbox exemption
- [#446](https://github.com/sceny/omarchy-devices/pull/446) Tests: the build-context test makes its own repository
- [#450](https://github.com/sceny/omarchy-devices/pull/450) Sandbox: list refused names in SKIPPED.txt without the archive's ./ prefix
- [#468](https://github.com/sceny/omarchy-devices/pull/468) Regression: the record shows the harness can fail on a known-bad input
- [#469](https://github.com/sceny/omarchy-devices/pull/469) Bridge: verified adb identity, separate cache links, bounded package reads
- [#471](https://github.com/sceny/omarchy-devices/pull/471) Hardening: scripted focus, saved files, call audio, thread ask, docs
- [#472](https://github.com/sceny/omarchy-devices/pull/472) Calls here: arm the click at once; test its lifecycle
- [#473](https://github.com/sceny/omarchy-devices/pull/473) Bridge: raw package reads draw on the app's byte budget
- [#474](https://github.com/sceny/omarchy-devices/pull/474) Bridge: stop signals through GLibUnix, no warning on the watcher's stderr
- [#476](https://github.com/sceny/omarchy-devices/pull/476) dev/sandbox: dev stop ends only the session it names
- [#477](https://github.com/sceny/omarchy-devices/pull/477) Public-text check reads titles, commit messages and develop pushes
- [#508](https://github.com/sceny/omarchy-devices/pull/508) Tests: DevelopNotice cannot reach the real gh
- [#510](https://github.com/sceny/omarchy-devices/pull/510) Public-text check: a CI run log names the rule, not the matched text
- [#270](https://github.com/sceny/omarchy-devices/pull/270) CI: the release brings develop level with a public-text status on the commit
- [#466](https://github.com/sceny/omarchy-devices/pull/466) Release 1.0.0 (CHANGELOG, version)
- [#513](https://github.com/sceny/omarchy-devices/pull/513) CHANGELOG 1.0.0: add the changes merged since the notes were written
- [#516](https://github.com/sceny/omarchy-devices/pull/516) README: link to Sceny and Learning Sceny
- [#517](https://github.com/sceny/omarchy-devices/pull/517) Test: the bomb PNG no longer builds a 2.7 GB buffer
- [#522](https://github.com/sceny/omarchy-devices/pull/522) Sandbox: share the run's limit across steps and units
- [#523](https://github.com/sceny/omarchy-devices/pull/523) Sandbox: place every container in sandbox.slice
- [#525](https://github.com/sceny/omarchy-devices/pull/525) dev/sandbox: run every sandbox container in sandbox.slice
- [#526](https://github.com/sceny/omarchy-devices/pull/526) Sandbox: document the sandbox.slice unit and test its refusal
- [#532](https://github.com/sceny/omarchy-devices/pull/532) dev/sandbox: clear a run's directory only when no container mounts it
- [#533](https://github.com/sceny/omarchy-devices/pull/533) Releasing: a chain step waits on another agent's active task
- [#539](https://github.com/sceny/omarchy-devices/pull/539) Tests: DevelopNotice builds the step's environment from nothing
- [#540](https://github.com/sceny/omarchy-devices/pull/540) Fail a pull request into develop with no review on its head
- [#542](https://github.com/sceny/omarchy-devices/pull/542) dev/sandbox: a develop run builds its image again when develop's dev/ changes
- [#545](https://github.com/sceny/omarchy-devices/pull/545) public-text: a stated gap passes the not-checked rule
- [#546](https://github.com/sceny/omarchy-devices/pull/546) AGENTS: a review is posted as a pull-request review
- [#547](https://github.com/sceny/omarchy-devices/pull/547) A push to develop fails only for the pull requests it merged
- [#549](https://github.com/sceny/omarchy-devices/pull/549) README: the Learning Sceny beta line near the top
- [#552](https://github.com/sceny/omarchy-devices/pull/552) Sandbox: Omarchy 4.5.0-3, the current release
- [#553](https://github.com/sceny/omarchy-devices/pull/553) Release and marketplace check: X.Y.Z version, install without scripts
- [#554](https://github.com/sceny/omarchy-devices/pull/554) Limits: over Wi-Fi, the screen and apps need the phone connected
- [#568](https://github.com/sceny/omarchy-devices/pull/568) public-text: a stated gap behind repeated or nested markers passes
- [#570](https://github.com/sceny/omarchy-devices/pull/570) public-text: read HTML comments, catch tallies and our own machine, quote only in body and commits, review-note open items
- [#572](https://github.com/sceny/omarchy-devices/pull/572) public-text: one checker for both repositories, and a check that fails when they drift
- [#573](https://github.com/sceny/omarchy-devices/pull/573) dev/sandbox: a run from a checkout behind GitHub's develop stops, and summary.json names its harness
- [#584](https://github.com/sceny/omarchy-devices/pull/584) dev/sandbox: a killed build's directory and working containers are removed
- [#585](https://github.com/sceny/omarchy-devices/pull/585) dev/sandbox verify-clean: the clear-builds hint names only a build's working containers
- [#586](https://github.com/sceny/omarchy-devices/pull/586) dev/sandbox: dev stop fails when the container is still listed after rm
- [#587](https://github.com/sceny/omarchy-devices/pull/587) Releasing: the owner's folder leaves a release candidate by a back date
- [#589](https://github.com/sceny/omarchy-devices/pull/589) release-prepare: a version develop names but never tagged is re-cut
- [#591](https://github.com/sceny/omarchy-devices/pull/591) dev/sandbox: every store call names its own --tmpdir
- [#600](https://github.com/sceny/omarchy-devices/pull/600) AGENTS: a folder skipped over 24 hours is reported to the plugin line
- [#603](https://github.com/sceny/omarchy-devices/pull/603) Rig: the selftest's reap sees only its own scope, and a lost keeper is named
- [#605](https://github.com/sceny/omarchy-devices/pull/605) dev/sandbox: dev status prints the start and end in UTC
- [#606](https://github.com/sceny/omarchy-devices/pull/606) Rig: a binding loop counts only at the plugin's own files
- [#611](https://github.com/sceny/omarchy-devices/pull/611) Public text: a test count written as a verdict fails the check
- [#613](https://github.com/sceny/omarchy-devices/pull/613) dev/sandbox: a dev session ends at its TTL in wall-clock time
- [#614](https://github.com/sceny/omarchy-devices/pull/614) Claude Code: deny podman system reset to the agents' Bash tool
- [#624](https://github.com/sceny/omarchy-devices/pull/624) develop-notice: a push run that ran out of time says so
- [#625](https://github.com/sceny/omarchy-devices/pull/625) public-text: read issues and their comments; catch "N checks of M"
- [#626](https://github.com/sceny/omarchy-devices/pull/626) develop-notice: assign a merge-queue push's notice to the pull request's author
- [#631](https://github.com/sceny/omarchy-devices/pull/631) Sandbox: a run can carry the release an upgrade starts from (--base)
- [#640](https://github.com/sceny/omarchy-devices/pull/640) README: the Moreably Learn beta line in place of Learning Sceny
- [#642](https://github.com/sceny/omarchy-devices/pull/642) Sandbox: pin Omarchy 4.6.0-1, Hyprland 0.57.2-12, Quickshell -15
- [#643](https://github.com/sceny/omarchy-devices/pull/643) Sandbox: no file capabilities in the images (labwc's cap_sys_nice=ep failed its exec)
- [#646](https://github.com/sceny/omarchy-devices/pull/646) Sandbox: a gha-runners profile, so the rig runs jca.gha-runners with its stand-in CLI
- [#647](https://github.com/sceny/omarchy-devices/pull/647) Rig: take the phone's APK from the sandbox image's cache, so `rig up` needs no network
- [#650](https://github.com/sceny/omarchy-devices/pull/650) Add the release hold on develop: dev/release-hold
- [#651](https://github.com/sceny/omarchy-devices/pull/651) Sandbox: `dev rig up` in a session gets --owner none, so the rig is not reaped at once
- [#657](https://github.com/sceny/omarchy-devices/pull/657) Release hold: fix takes the reviewed head, docs cover both merges
- [#661](https://github.com/sceny/omarchy-devices/pull/661) Docs: say an urgent fix does not use the release hold
- [#662](https://github.com/sceny/omarchy-devices/pull/662) Release hold: fix reads the merge queue before it lifts the lock

### Upgrading

- **The tabs can change order after the upgrade**: a stored `deviceOrder` is
  now honoured, so devices you reordered before show in that order.
- **A firewall problem card can appear after the upgrade**, with *Fix*, when
  the firewall does not let KDE Connect in.
- **The firewall's fix** opens KDE Connect's ports to every private network
  (home, office) and to your mesh, instead of only the network you were on.
  Rules you have stay.
- **This computer** has a *Mesh network* row (optional).
- **A device's screen can fill its window** (`screenStretch`, off): new key, written on your next change.
- **Sound has a third place**, *Both* (`appSound` accepts `both`; Android 13). Your stored `here` and `phone` are unchanged.
- **Notifications are stacked per app and conversation**: with several from one app the panel shows the newest with a count; the rest open on a click.
- **Problems that need nothing from you are fixed by themselves**: a dead mount, lost notifications or link, a stopped KDE Connect on a set-up computer. The *Fix* card shows only if the problem remains.
- **A Wi-Fi or mesh adb connection is matched only at an address KDE Connect reports for the device** (or the mesh address you picked or confirmed on *From anywhere*). Before, an adb entry could be matched by what it announced or answered; that is no longer identity. USB is matched as before: by the device's own serial, else by its name. With Wi-Fi adb and KDE Connect away, the screen and apps no longer find the device by themselves: connect it by USB, or pick the device on *From anywhere*. A mesh address found only by the device's name is not used until you pick it.
- Nothing else in your settings is rewritten; new keys (`closedProblems`)
  appear on your next change.

## 0.8.7 — 2026-12-09

### Fixes

- A copy out of the device's storage has a size limit and leaves nothing behind when it fails, and only files on that device's own storage are read (#768).

## 0.8.6 — 2026-12-07

### Fixes

- The panel loads again on Omarchy 4.6.0, whose own WheelScroll took the place of the plugin's (#648).
- The panel loads with Qt 6.12, which shows a file only the components its folder's `qmldir` lists: every component is listed, and a test fails when one used by name is not (#365).
- Opening a conversation with a picture no longer logs a binding loop on the picture's preview (#160).
- The screen and apps connect to a device over Wi-Fi only at an address KDE Connect has verified for it. A device whose KDE Connect is away and that has only Wireless debugging is connected over USB once (#469).
- A file opened from a message is linked in a folder of its own, with an extension from a fixed list of types, and a picture is shown only from a file the plugin wrote itself (#469).
- An app's package is read in bounded pieces within one budget per app, a package that claims to be huge is refused before it is read, and an app that cannot be read safely shows no icon and is not tried again (#469, #473).
- Saving or opening a file from the device's storage reads only a regular file on that storage, and keeps its date (#318, #471).
- Root steps start from `/usr/bin/pkexec` (#471).
- Pairing the screen with a QR code connects even when the phone takes a few seconds to trust this computer: the connect is made again until adb holds the phone, and a pairing that never connects says so and offers to pair again instead of reading as done (#704).

## 0.8.5 — 2026-10-14

### Fixes

- An attachment you did not ask for no longer opens: only the attachment you clicked is opened, and a picture is always opened as the copy decoded in the sandbox, whatever name or type the phone gives it (marketplace review omacom/omarchy-plugin-marketplace#10096).
- A gallery photo's copy button now copies the same sandbox-decoded picture that opening it shows, never the phone's file as it came; a picture that cannot be read safely is not copied, and any other file is copied from a copy made here (marketplace review omacom/omarchy-plugin-marketplace#10096).

## 0.8.4 — 2026-10-14

### Fixes

- A paste no longer makes the shell read the clipboard unbounded or wait on it: the text is read when you paste, outside the shell, with a size limit and a deadline, and a slow or failed read inserts nothing (marketplace review omacom/omarchy-plugin-marketplace#10096).
- The shell never takes part in a clipboard transfer: copy, cut, paste and selecting text go through one door that runs the system's clipboard tools outside the shell, with a size limit and a deadline, so a program that never reads what you copied (or never finishes what it pastes) cannot freeze the bar. In a field, Ctrl+C, Ctrl+X, Ctrl+V, Ctrl+A and Shift with the arrow keys work as before, and the mouse still places the cursor and selects (a drag, Shift+click, a word on a double click, all on a triple). A message in a conversation is copied by a double click; it can no longer be selected by dragging. A gallery photo is no longer dragged out of the panel: use its copy button, then paste it where you want it (marketplace review omacom/omarchy-plugin-marketplace#10096; `docs/architecture/001`).

## 0.8.3 — 2026-10-13

### Highlights

- **Text fields never read the clipboard until you paste**: a field is
  built on a text edit, which asks only which formats the clipboard offers
  and reads its text when you paste (Ctrl+V, Shift+Insert). Focusing a
  field, or another program copying while one has the keyboard, makes the
  shell read nothing. Typing, accented characters, Esc's steps, drafts and
  suggestions work as before; Enter stops at the field. A field holds at most
  32767 characters, as before, and a paste is cut to that before it is
  inserted, so a huge paste or a line-broken one is instant instead of
  stopping the shell. Middle-click paste and dropping text onto a field no
  longer insert anything.
- **A window is found by its exact title**: opening the device's screen or
  an app focuses an open window by its address and otherwise starts it
  directly, with each part of the command kept as it is.
- **Clipboard: a copy leaves on your click**: the Clipboard shortcut is the
  only way a copy is sent to a device. The plugin turns KDE Connect's
  automatic sharing off for each paired device that has no choice of its
  own, and leaves a choice you made there alone. `docs/security.md` says so.
- **Call details are kept short**: a caller's name and number are cut to
  the same length as other device text before they are used.

### Issues

- [#137](https://github.com/sceny/omarchy-devices/issues/137) Marketplace review: omacom/omarchy-plugin-marketplace#10096 (a focused text field made the shell read the clipboard's whole text)

## 0.8.2 — 2026-10-11

### Highlights

- **Text fields no longer read the clipboard while they are not in use**: a
  field is editable only while it has the keyboard, so a hidden composer,
  reply or search field no longer makes the shell read whatever another
  program put on the clipboard, however large. Typing, Esc's steps, drafts
  and suggestions work as before.
- **No typed text or clipboard in a log**: the screen window's log keeps only
  the two lines that tell the plugin the phone turned or folded. It is kept in
  memory (`$XDG_RUNTIME_DIR`), readable by you alone, and removed when the
  window closes; logs an earlier version left in the cache are removed.
- **Text from a device is capped**: notifications (title, text, the newest
  100, the newest 50 messages of a conversation), text messages, app names and
  contact files are cut to a size no real device reaches before they reach the
  panel.
- **A track's art is read only from KDE Connect's art cache**, one picture at a
  time per player.
- **The cache folder is yours alone** (`~/.cache/sceny.devices`, mode 0700), and
  the screen's stills no longer fall back to `/tmp` without a runtime folder.

### Issues

- [#170](https://github.com/sceny/omarchy-devices/issues/170) Text fields read the clipboard on every change, before any paste

### Upgrading

- Nothing in your settings changes.

## 0.8.1 — 2026-10-10

### Highlights

- **Private text stays off command lines**: a reply to a notification, a
  text or link sent to the phone, a ping's message and a number to call back
  reach the plugin's helper over stdin, never as command-line arguments,
  which any local process can read. The one-time code for pairing a phone's
  screen link is never on a command line either.

### Issues

- [#162](https://github.com/sceny/omarchy-devices/issues/162) The adb pairing password is on two command lines (qrencode, adb pair)
- [#137](https://github.com/sceny/omarchy-devices/issues/137) Marketplace review of 0.8.0: a notification reply's text was a command-line argument

### Upgrading

- Nothing in your settings changes. The call-back notice no longer repeats
  the number.

## 0.8.0 — 2026-10-05

### Highlights

- **Screen**: the phone's screen on your desktop, docked under its chip in
  the phone's own shape and turning as you turn it, or as a window; your
  mouse and keyboard, the clipboard both ways, files dropped on it. Set up
  from the panel, once.
- **Apps**: each of the phone's apps in a window of its own, tiled with
  the rest, with its icon; pinned and recent rows, All apps with search,
  a notification's app opened in a window; Shift+Enter pops one out.
- **Setup that just works**: a device's page says what it can do, and
  one switch per feature does every step the plugin can, here and on the
  phone, then carries on by itself after the one step left to you. The
  panel installs what the computer is missing; KDE Connect's own app is
  no longer needed.
- **Settings in one shape**: it starts with whether everything works and
  lists each problem once, where its cause is, with *Fix all* and *Fix
  with AI*; My devices, For all devices, This computer. A red line on the
  main page says when something needs you.
- **A password only for what is shown**: a card says why and lists every
  package and firewall rule before the prompt; only that runs.
- **Repairs by itself**: the gallery after a phone restart, notifications
  dismissed while the device was away or gone quiet after pairing again,
  the screen once the phone is back; a device the phone's link lost while
  its screen still answers keeps its screen and apps, and one *Fix* finds
  it again.
- **Fix with AI**: your default coding agent opens on a problem, as
  Omarchy opens it, with the plugin's guide; what it fixes that the
  plugin's fix missed, it offers to report, with nothing private in it.
- **Docs**: one page per feature, a Setup section, Security and privacy.

### Issues

- [#2](https://github.com/sceny/omarchy-devices/issues/2) Screen mirroring with scrcpy
- [#116](https://github.com/sceny/omarchy-devices/issues/116) Phone apps in their own windows
- [#126](https://github.com/sceny/omarchy-devices/issues/126) Setup that just works: one model of sources and features, Settings for it
- [#128](https://github.com/sceny/omarchy-devices/issues/128) Setup items: features from the items they need, sources as modules
- [#121](https://github.com/sceny/omarchy-devices/issues/121) Troubleshooting that fixes itself, for every capability
- [#63](https://github.com/sceny/omarchy-devices/issues/63) Setup checks name the phone permission a feature is missing
- [#101](https://github.com/sceny/omarchy-devices/issues/101) Fix with AI: Omarchy's agent on the plugin's errors
- [#99](https://github.com/sceny/omarchy-devices/issues/99) Photos could not read the phone, and KDE Connect's mount error popped up again and again
- [#4](https://github.com/sceny/omarchy-devices/issues/4) Notifications dismissed on the device stayed in the panel
- [#95](https://github.com/sceny/omarchy-devices/issues/95) No notifications after unpairing from the computer and pairing again
- [#52](https://github.com/sceny/omarchy-devices/issues/52) A hidden System UI "1 more notification" showed in the panel
- [#33](https://github.com/sceny/omarchy-devices/issues/33) Now playing kept a player the phone had hidden
- [#31](https://github.com/sceny/omarchy-devices/issues/31) The messages resync after a KDE Connect restart, checked

### Pull requests without an issue

- [#125](https://github.com/sceny/omarchy-devices/pull/125) Sections: one header height, folds that fade alike; Apps polish
- [#130](https://github.com/sceny/omarchy-devices/pull/130) Docs for 0.8, and found by what it does
- [#132](https://github.com/sceny/omarchy-devices/pull/132) Docs: features for show, setup as its own section, security and privacy
- [#133](https://github.com/sceny/omarchy-devices/pull/133) Docs: features as features; Built on at the README's end

### Upgrading

- **Settings has one shape** with one device or many: the status, My
  devices (your device is in the list; its own settings are on its page),
  For all devices with two or more, This computer (once Connection). The
  KDE Connect settings row is gone. Nothing in your settings is
  rewritten; new keys appear on your next change.
- **Apps** joins your saved order of sections, switched on, and shows
  once a device's screen is set up. **Screen** joins the device's
  shortcuts when its screen is first set up, once.
- **New, per device:** *Opens under the bar* for the screen, an app's
  sound here or on the phone, and the Screen and apps switch; all on in
  the ways they were.
- **New optional packages**, installed from the panel on a click, after a
  card: scrcpy, android-tools and android-udev for the screen and apps;
  sshfs for the gallery.

## 0.7.0 — 2026-10-02

### Highlights

- **Several devices**: a tab and a chip each, and settings for each one.
- **Calls** ring in the bar; a missed call offers to call or text back.
- **Gallery and Received**: the phone's newest photos and videos, and the
  files it sent you.
- **Setup**: checks with fixes, a QR code for the app (Android or iPhone),
  a pairing pop-up with the key, and a demo phone to look around first.
- **Make it yours**: edit the page in place, drag anything to reorder.
- **Keyboard**: one cursor that slides, and messages fully by keyboard.
- **Safety**: every image from the phone is decoded in a sandbox.

### Issues

- [#72](https://github.com/sceny/omarchy-devices/issues/72) Many devices, step 1: profiles, settings read as defaults, chips and attention
- [#73](https://github.com/sceny/omarchy-devices/issues/73) Many devices, step 2: tabs, per-device pages, chips in the pill, the pairing card
- [#74](https://github.com/sceny/omarchy-devices/issues/74) Many devices, step 3: Settings for devices
- [#75](https://github.com/sceny/omarchy-devices/issues/75) Many devices, step 4: the Connection page and Reconnect
- [#58](https://github.com/sceny/omarchy-devices/issues/58) Incoming and missed calls in the bar and the panel
- [#65](https://github.com/sceny/omarchy-devices/issues/65) The phone's newest photos in the panel (Gallery)
- [#37](https://github.com/sceny/omarchy-devices/issues/37) Inbox of files received from the device
- [#81](https://github.com/sceny/omarchy-devices/issues/81) Edit a device's page in place
- [#84](https://github.com/sceny/omarchy-devices/issues/84) The bar joins edit in place
- [#92](https://github.com/sceny/omarchy-devices/issues/92) Pairing: a pop-up and a glow when a device asks to pair
- [#62](https://github.com/sceny/omarchy-devices/issues/62) Preview the panel with a demo phone before setting up
- [#64](https://github.com/sceny/omarchy-devices/issues/64) A QR code to install the phone app
- [#69](https://github.com/sceny/omarchy-devices/issues/69) Find a paired device that is away, and say why when it cannot
- [#105](https://github.com/sceny/omarchy-devices/issues/105) Gallery: decode the phone's files in a sandbox
- [#107](https://github.com/sceny/omarchy-devices/issues/107) Images from the phone decoded by the shell, unsandboxed
- [#100](https://github.com/sceny/omarchy-devices/issues/100) Gallery asked for the mount on every open after a failure
- [#102](https://github.com/sceny/omarchy-devices/issues/102) Messages: a conversation opened while another loaded stayed on skeletons
- [#108](https://github.com/sceny/omarchy-devices/issues/108) Demo mode showed the real device's nickname
- [#67](https://github.com/sceny/omarchy-devices/issues/67) The line under the pill covered only part of it

### Pull requests without an issue

- [#111](https://github.com/sceny/omarchy-devices/pull/111) One keyboard cursor and one Esc everywhere, messages by keyboard, pictures open sandboxed
- [#104](https://github.com/sceny/omarchy-devices/pull/104) The hand cursor over the panel's buttons
- [#87](https://github.com/sceny/omarchy-devices/pull/87) The resting glyph with nothing paired
- [#112](https://github.com/sceny/omarchy-devices/pull/112) The user guide: a picture per topic, from demo mode

### Upgrading

- **Received** and **Gallery** join your saved order at the end, switched
  on; each shows only while it has something.
- The Devices section is gone; its switch is ignored. Nothing in your
  settings is rewritten.

## 0.6.1 — 2026-09-28

### Docs
- A new picture for the marketplace and the README: the pill in the bar,
  the panel with shortcuts, Now playing and notifications, and the
  messages view, in one shot.
- A one-screen README, a short user guide (getting started, the panel,
  messages, settings, troubleshooting) and the technical pages apart.

### Fixed
- Demo mode shows every feature even while the real phone is away: the
  messages view no longer refuses to open, and the shortcuts are no
  longer dimmed.

## 0.6.0 — 2026-09-27

### Panel
- Every click that goes to the device shows it is waiting: the clicked
  control (the dismiss X, a notification's action or reply button, a
  shortcut, the pairing buttons, next and previous) turns into a small
  ring until the device's answer shows, not only until the call returns.
  A dismiss the phone never confirms brings the X back and says so. The
  line under a click ("Dismissed") shows once the device has answered.
- Chat notifications (WhatsApp, Signal and other group or one-to-one
  chats) show each sender's name and messages the way the phone does,
  instead of raw `<b>` and `<br/>` markup. Folded, it shows the latest
  message and its sender; *Show all* shows the whole conversation. A
  group's unread count, which came glued to its name ("Book club
  (8 messages)"), shows beside the name, dimmed (#39). The text is always
  shown as plain text, so nothing in a message is interpreted.
- Scrolling follows the wheel: a long spin goes as far as it was spun
  and a nudge moves a little, instead of about one step per spin; a
  touchpad moves the lists with the fingers. On the main page, the
  conversation list, the messages and the new-message suggestions.
- Demo mode waits as long as a phone about takes, so the waiting states
  can be looked at; `pressDismiss` presses a demo notification's X.

### Messages
- The conversation list and a conversation that is opening show
  skeletons when loading takes more than a quarter second; the messages
  ease in when they land. The conversation's header and the composer stay
  on the pane's edges while the panel resizes, and the name crossfades in
  place when moving between conversations. Loading older messages, a
  message being sent and an attachment being fetched show the ring.
- Pressing an action (such as *Mark as read*) or sending a reply on a
  text-message notification in the panel marks its conversation read in
  the messages view at once, instead of when the phone reports it.
- When KDE Connect restarts, the plugin asks the phone for its
  conversations again, so nothing from the previous run stays stale.

### Fixed
- Opening a conversation could show only its latest message, with no
  older ones to scroll to, after the plugin had asked the phone for every
  conversation (at start, or after KDE Connect restarted). The count KDE
  Connect sends after that is how many messages it holds, not how long
  the conversation is; only the answer to a page the plugin asked for is
  taken as that now.

## 0.5.0 — 2026-09-26

### Bar
- Choose what the bar shows beside the device glyph, in order: connection
  (Wi-Fi, Bluetooth, crossed out while away), battery, battery %,
  notification and unread-message counts, now playing, and a notification
  count bubble on the glyph (#3).
- The new default is the bubble and the battery only when low: a healthy
  device with nothing new is the glyph alone.

### Panel
- Order the sections (Devices, Shortcuts, Now playing, Notifications) in
  Layout settings, with the arrows or Shift+K/Shift+J; each has its own
  switch.
- Shortcuts fold like the other sections; folded, they become a row of
  icons in the header that still work.
- Notifications hides while there are none.
- Send text or a link to the device: a Send text shortcut opens a field;
  text lands on the device's clipboard, a link arrives ready to open, and
  Ctrl+Enter sends it as a ping with that message (#10).
- Cellular signal bars beside the network type on the meta line
  (`󰣸 LTE`) (#11).

### Fixed
- Sending a notification reply with Enter opened the reply field again.

### Upgrading
- The `showPercent` setting is gone: the bar follows the Bar settings
  (`barIndicators`, `batteryLowOnly`). For the old pill (`󰄜 63%`), tick only
  Battery % there and turn *Battery only when low* off.

## 0.4.0 — 2026-09-26

The first public release, as `sceny.devices`.

### Text messages
- A two-pane view inside the panel: conversations with unread marks, a
  one-click unread filter and search; the conversation with day headers,
  history that loads as you scroll, and reply.
- New messages with a recipient search over contacts and past threads.
- Picture messages (MMS) with previews that open full size.
- The conversation last open comes back; unsent drafts are kept while you
  switch (in memory only).
- Text-message notifications expand to the full text and open their
  conversation.

### Devices
- Phones, tablets, laptops, computers and TVs, each with its own glyph.
- A Devices section when there is a choice: switch, pair, accept or reject a
  request with its verification key, unpair.
- Setup checks (installed, running, firewall, paired, connected) with a fix
  for what can be fixed here, and the steps on the phone.

### Panel
- Shortcuts you choose and order; media as a carousel of the device's
  players with seek and volume; notifications with reply, dismiss and the
  app's own actions.
- Sections fold, on the main page and in settings, and remember it.
- Results show as a toast, or in Omarchy's on-screen display when the panel
  is closed.
- Page changes and the panel's size animate at one pace.
- Demo mode for screenshots, with made-up notifications and conversations.
