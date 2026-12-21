- **Tyrano (mvjs)**: add a Tyrano-scoped CSS layer to the limited jQuery shim —
  parse loaded stylesheets and runtime `insertRule`s into rules, match
  class/id/tag/descendant selectors with specificity + source order, and expose
  cascaded values through `getComputedStyle` and the `.css()` getter (inline
  style and `!important` included). Skips unsupported pseudo/at-rules safely;
  no layout/drawing yet.
