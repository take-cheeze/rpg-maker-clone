- **Tyrano (mvjs)**: the limited jQuery shim's `cloneNode(true)` no longer
  throws "not a function" when an element has text/comment children (those
  nodes have no `cloneNode`). Non-element children are now cloned as text
  nodes. Fixes jQuery `.clone()` over DOM subtrees during background/chara
  layer transitions.
