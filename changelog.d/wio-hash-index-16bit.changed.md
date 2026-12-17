- **Wio build**: a Hash's lookup index has 16-bit slots, two a key (nfcxx
  21946fb16). The hashes a map keeps by event id and tile took 2 KB of index
  each; they take 512 bytes. With the `Scene::Map` layout change the least
  free heap over the 543 maps of the Nepheshel test bed goes from 8.5 KB (map
  166) to 13.3 KB, and 166 no longer refuses a heap growth.
