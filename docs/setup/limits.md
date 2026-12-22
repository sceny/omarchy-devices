[Devices](../../README.md) › Setup › What it cannot do

# What it cannot do

The panel shows what KDE Connect sends. Today it does not:

- send **ongoing** notifications (navigation, timers, downloads);
- pass on an app's **buttons** (*Mark as read*) or the phone's **read
  state**;
- carry **RCS** chats (only SMS and MMS);
- keep each player's **position**: only the playing one has a seek bar;
- **save** a gallery file larger than 4 GB, or open one larger than 2 GB:
  copy it with Files instead;
- on an **iPhone**, share notifications, texts or media: files and the
  clipboard only, while the app is open;
- answer a call, carry its audio, or say when it was **answered or ended**:
  a ringing card gives up after 45 s, and a call you decline shows as
  missed ([#60](https://github.com/sceny/omarchy-devices/issues/60)).
- keep a text field from reading the **clipboard** while you type in it: Qt
  reads what another program copied each time the clipboard changes, whatever
  its size, and has no switch for it. The panel's fields are editable only
  while they have the keyboard, so this lasts only while you type in one
  ([#170](https://github.com/sceny/omarchy-devices/issues/170)).

## The screen and apps

- Apps in windows need **Android 10** or newer; older phones open only the
  whole screen.
- An app that **protects its screen** (many banks) shows black.
- A notification opens its **app**, not that message: the phone does not
  offer it yet ([#122](https://github.com/sceny/omarchy-devices/issues/122)).

## What the phone hides

Like the phone, it hides what the phone hides: a paused player Android dropped
([#33](https://github.com/sceny/omarchy-devices/issues/33)), One UI's "1 more notification" ([#52](https://github.com/sceny/omarchy-devices/issues/52)).
