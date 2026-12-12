# prismarine_ui

The package keeps a game's UI as data that the simulation owns. A screen has a name, an open flag and items, and an
item holds values under keys: null, a bool, a double or a String. The simulation changes the model in its tick. The
UI isolate keeps a replica and draws the open screens with its own widgets. The game's logic stays where it is, and
the widgets show only what the model holds.

A change stamps the screen or the item with the model's `clock`, the game time that the host sets before each tick. A
widget can time an animation from it with the game's clock, so a paused game pauses the animation too.

## Deltas

`takeDelta` sends what changed since the last take: for each screen that changed, its open flag and time, the names
of the items removed and the items changed. A changed item carries the keys set or removed since the last take. An
item that is new or lost a key comes whole, which keeps its keys in the order of the model. The model also holds
`replaced`, the names of the host's views that the UI draws in their place: a renderer leaves them out of its frames
while the simulation keeps running them. The set is sent when it changes.

The replica changes its screens, items and values in place. Each delta raises the `version` of each screen that it
changed and sets the `version` of each item that it changed to the screen's. A screen's `itemsVersion` is the version
that last added or removed one of its items. A widget built from a screen holds while the versions that it read hold.
A cursor that moves on a screen changes one item. The painter of the screen's meshes paints its new values without
a new build of the screen.

A delta has the form of a reset byte, the changed screens and then the replaced views when they changed. Counts and
string lengths are unsigned LEB128, strings UTF-8 and doubles 8 little-endian bytes. After `sendAll`, as after a
snapshot's read or for a new replica, the next delta resets the replica and sends every screen whole.

## Snapshots and input

`registerUiSnap` registers the model as a known object of a `prismarine_snap` snapshot: the reader fills the model
that its fresh simulation already has. A `UiEvent` is an input of a widget, `[screen, item, action, value]` in a
route's frame line. The host delivers it at the next tick boundary, so a replay of the route gives the same input at
the same tick.

## Checks

Run `dart test` in `packages/prismarine_ui`.
