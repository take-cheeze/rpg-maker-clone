- Ren'Py classes deriving from `renpy.Displayable` can be shown as images
  (`image x = MyWidget()`, `show`, `show expression`, `scene`), take mouse,
  key and timeout events there, and draw with `renpy.Render`'s `place`,
  `zoom`, `subsurface` and `canvas()`. `Text`, `Transform`, `Composite`,
  `Fixed`, `HBox`, `VBox`, `Crop`, `Tile`, `Frame` and `DynamicDisplayable`
  can be made and rendered from Python.
