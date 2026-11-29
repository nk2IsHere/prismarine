/// A UI model that a game's simulation owns as plain data: screens with
/// items and their values. Its changes reach a replica on the UI isolate as
/// bytes, a snapshot holds it, and the input events of its widgets go back
/// through a route.
library;

export 'src/ui_codec.dart' show decodeUiDelta, encodeUiDelta;
export 'src/ui_event.dart';
export 'src/ui_model.dart';
export 'src/ui_snap.dart';
