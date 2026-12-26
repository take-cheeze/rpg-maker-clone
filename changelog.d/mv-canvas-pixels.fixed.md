- **MV/MZ:** a 2D canvas's `getImageData` and `putImageData` copy whole rows
  instead of going pixel by pixel through JavaScript, and drawing an image that
  is not rotated is faster.
