# prismarine_ui

prismarine_ui holds a UI model that a game's simulation owns as plain data, so that Flutter widgets on the UI isolate
can draw the game's screens while the game's own logic decides what they show. The details are on [the area
page](../../docs/areas/ui.md).

## Usage

The simulation keeps a `UiModel`. It opens and closes screens and sets the values of their items: a bool, a double or
a String under a key. After each tick `takeDelta` returns the changes as bytes, or null when nothing changed. The UI
isolate applies them to a `UiReplica` and rebuilds the widgets of the screens in its `changed` set. A widget's input is
a `UiEvent` that the host records with the frame's input and gives the simulation at the next tick.

`registerUiSnap` registers the model's snapshot codec. A model read from a snapshot sends itself whole with its next
delta, so a replica that applies it shows the restored screens.

```dart
final model = UiModel()
  ..open('notification')
  ..set('notification', 'text', 'text', 'Lukas will remember that.');
final replica = UiReplica()..apply(model.takeDelta()!);
assert(replica.get('notification', 'text', 'text') == 'Lukas will remember that.');
```
