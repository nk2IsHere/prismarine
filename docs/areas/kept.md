# prismarine_kept

`KeptMap`, `KeptSet` and `KeptList` are collections that keep their storage when you clear them. The maps and sets of
the Dart VM free their storage on `clear()`. Refilling them in the next frame allocates again. Use a kept
collection for state that a frame clears and fills again, such as the set of objects drawn in this frame.

A kept map or set compares keys by `==` and `hashCode`, or by identity with its `identity` constructor. Iteration
follows the order of insertion. A change during iteration throws, as with the default map. An entry removed and added
again goes to the end. Once removals leave half of a kept map's entries free, it packs the rest in its own storage,
which suits a map whose entries move to the end each frame, such as the rows of a pass in the writer's order.

## Checks

Run `dart test` in `packages/prismarine_kept`.
