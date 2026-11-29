/// An input that a widget of the UI made: [action] on [item] of [screen],
/// with a [value] that is null, a bool, a double or a String. A route
/// records it and the simulation receives it at a tick boundary.
final class UiEvent {
  const UiEvent(this.screen, this.item, this.action, [this.value]);

  final String screen, item, action;
  final Object? value;

  /// The event in a route's frame line: `[screen, item, action]`, with the
  /// value last when it is not null.
  List<Object?> toJson() => [screen, item, action, ?value];

  /// The event of [json] from [toJson]. Throws a [FormatException] on
  /// another form.
  factory UiEvent.fromJson(Object? json) => switch (json) {
    [final String s, final String i, final String a] => UiEvent(s, i, a),
    [final String s, final String i, final String a, final Object? v]
        when v is bool || v is String || v is num =>
      UiEvent(s, i, a, v is num ? v.toDouble() : v),
    _ => throw FormatException(
      'a UI event has the form [screen, item, action, value?]: $json',
    ),
  };

  @override
  bool operator ==(Object other) =>
      other is UiEvent &&
      other.screen == screen &&
      other.item == item &&
      other.action == action &&
      other.value == value;

  @override
  int get hashCode => Object.hash(screen, item, action, value);

  @override
  String toString() => 'UiEvent($screen, $item, $action, $value)';
}
