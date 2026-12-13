import 'package:flutter_test/flutter_test.dart';
// The order is the runner's own, not part of the package's API.
// ignore: implementation_imports
import 'package:prismarine_render/src/present_order.dart';

void main() {
  test('frames finished in order give each picture in turn', () {
    final order = PresentOrder<String>();
    final a = order.submit(), b = order.submit();
    order.finished(a, 'a');
    expect(order.latest, 'a');
    order.finished(b, 'b');
    expect(order.latest, 'b');
  });

  test('a frame finished after a later one keeps the later picture', () {
    // Two frames on the GPU whose completions come in reverse order, as
    // Vulkan's fences allow: the earlier picture would show again.
    final order = PresentOrder<String>();
    final a = order.submit(), b = order.submit(), c = order.submit();
    order.finished(b, 'b');
    order.finished(a, 'a');
    expect(order.latest, 'b');
    order.finished(c, 'c');
    expect(order.latest, 'c');
  });
}
