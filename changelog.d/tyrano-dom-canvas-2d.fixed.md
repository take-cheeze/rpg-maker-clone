- Tyrano DOM: provide a 2D canvas context for offscreen `<canvas>` elements so
  Tyrano plugins (e.g. drag-and-drop alpha hit tests) can use
  `getContext('2d')`/`drawImage`/`getImageData`.
