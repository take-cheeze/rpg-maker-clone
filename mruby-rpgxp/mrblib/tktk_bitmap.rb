# frozen_string_literal: true

# InvertColor and BlendBlt of tktk_bitmap.dll, for a game run without a host for its DLLs (docs/rgss-dll.md). The light
# script by the same author cuts the lights of a dark map out of its darkness with them: without, the map is all black.
class Win32API
  fallback('tktk_bitmap', 'InvertColor') do |id|
    target = Trgssx.find(id)
    target ? (RGSS.bitmap_invert(target); 0) : -1
  end

  fallback('tktk_bitmap', 'BlendBlt') do |id, x, y, source, *rest|
    target = Trgssx.find(id)
    from = Trgssx.find(source)
    target && from ? (RGSS.bitmap_blend(target, x, y, from, *rest); 0) : -1
  end
end
