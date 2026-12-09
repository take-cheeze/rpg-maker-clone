# Image attributes (renpy.org/doc/html/displaying_images.html#image-
# attributes), `layeredimage` (layeredimage.html), `image x:` ATL images and
# parameterised transforms: the pure parts in Renpy, the drawing in
# RenpyVN::PlayScene (reopened below).
module Renpy
  # Statement words a say's speaker can never be, so `play music "a.ogg"`
  # stays an audio statement rather than a say with attributes.
  SAY_KEYWORDS = %w[play queue stop show hide scene call jump image define default init python window nvl
                    pause with return label menu transform screen style translate voice camera layeredimage
                    if elif while else for pass at as behind onlayer zorder expression].freeze

  # A say with image attributes or a `with` clause -- `e happy "Hi"`,
  # `e @ sad "Hi"`, `e "Hi" with dissolve` -- as [who, text, attrs] (see
  # say_attrs_of); nil for any other line.
  def self.say_attributes(line)
    m = line.match(/\A([^"']*?)\s*("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')(?:\s+with\s+(.+?))?\s*\z/m)
    return nil if m.nil?
    pre = m[1].gsub("@", " @ ").split
    return nil if pre.empty? && m[3].nil?
    who = pre.shift
    return nil if !who.nil? && (!who.match?(/\A[A-Za-z_]\w*\z/) || SAY_KEYWORDS.include?(who))
    attrs = []
    temp = nil
    pre.each do |w|
      if w == "@"
        return nil unless temp.nil?
        temp = []
      elsif w.match?(/\A-?[A-Za-z_]\w*\z/)
        (temp || attrs).push(w)
      else
        return nil
      end
    end
    [who, unquote(m[2]), say_attrs_of(attrs, temp || [], m[3])]
  end

  # [attributes, temporary attributes, with expression or nil]; nil when
  # the say has none of them.
  def self.say_attrs_of(attrs, temp, with)
    attrs.empty? && temp.empty? && with.nil? ? nil : [attrs, temp, with]
  end

  # Ren'Py's choose_image: among names of tag, those whose attributes are
  # all required or optional and include every required one; the most
  # attributes wins, an exact match breaks a tie. nil when none fits.
  def self.choose_image(names, tag, required, optional)
    best = -1
    matches = []
    names.each do |n|
      w = n.split
      next unless w[0] == tag
      attrs = w[1..]
      next unless attrs.all? { |a| required.include?(a) || optional.include?(a) }
      next unless required.all? { |r| attrs.include?(r) }
      len = attrs.uniq.size
      next if len < best
      matches = [] if len > best
      best = len
      matches.push(n)
    end
    return nil if matches.empty?
    matches.find { |n| n.split[1..] == required } || matches.sort[0]
  end

  # The image a tag shows when words (attributes, `-x` removing one) are
  # asked of it while current (nil: not showing) is shown: the asked ones
  # are required, the shown ones optional. A layered image takes any
  # attribute set its groups allow.
  def self.resolve_attributes(project, names, tag, words, current)
    neg = words.select { |w| w.start_with?("-") }.map { |w| w[1..] }
    req = words.reject { |w| w.start_with?("-") }
    opt = current.nil? ? [] : current.split[1..].reject { |a| neg.include?(a) || req.include?(a) }
    li = project.layered[tag]
    return choose_image(names, tag, req, opt) if li.nil?
    got = layered_choose(project, tag, li, req, opt)
    got.nil? ? nil : ([tag] + got).join(" ")
  end

  # Every image name the project defines: image statements, ATL and
  # layered images, and files under game/images (lowercased, no extension).
  def self.image_names(project)
    names = project.images.keys
    project.transforms.each_key { |k| names.push(k[6..]) if k.start_with?("image ") }
    project.layered.each_key { |k| names.push(k) }
    image_file_names("#{project.dir}/game/images", names)
    names.uniq
  end

  def self.image_file_names(dir, out)
    return out unless File.directory?(dir)
    Dir.foreach(dir) do |e|
      next if e.start_with?(".")
      if File.directory?("#{dir}/#{e}")
        image_file_names("#{dir}/#{e}", out)
      elsif IMAGE_EXTS.include?(File.extname(e).downcase)
        out.push(e.sub(/\.[^.]*\z/, "").downcase)
      end
    end
    out
  end

  # An `image x:` ATL block or a layered image, as an image_spec:
  #   [:atl, name, instructions, spec of its first displayable]
  #   [:layers, [spec or [:choose, [[condition or nil, spec], ...]], ...]]
  # nil when name is neither.
  def self.image_block_spec(project, name, depth)
    tf = project.transforms
    instrs = tf.nil? ? nil : tf["image #{name}"]
    unless instrs.nil?
      first = instrs.find { |i| i[0] == :child }
      fs = first.nil? ? [:unsupported, "ATL image without a displayable"] : displayable_spec(project, first[1], depth + 1)
      return [:atl, name, instrs, fs]
    end
    all = project.layered
    return nil if all.nil?
    words = name.split
    i = words.size
    while i > 0
      key = words[0...i].join(" ")
      return layered_spec(project, key, all[key], words[i..], depth) if all.key?(key)
      i -= 1
    end
    nil
  end

  def self.image_block_unsupported(spec)
    case spec[0]
    when :atl then image_unsupported(spec[3])
    when :choose
      spec[1].each do |_, s|
        u = image_unsupported(s)
        return u unless u.nil?
      end
      nil
    else
      spec[1].each do |s|
        u = image_unsupported(s)
        return u unless u.nil?
      end
      nil
    end
  end

  def self.describe_image_block(spec)
    case spec[0]
    when :atl
      n = spec[2].count { |i| i[0] == :child }
      "atl #{n} frame#{n == 1 ? '' : 's'} from #{describe_image(spec[3])}"
    when :choose
      spec[1].map { |c, s| "#{c.nil? ? 'else' : 'if ' + c}: #{describe_image(s)}" }.join(" ")
    else "layers #{spec[1].map { |s| describe_image(s) }.join(' + ')}"
    end
  end

  # ---- layeredimage ---------------------------------------------------------

  # Body lines [[line_no, indent, text], ...] -> [layers, [[line_no, text],
  # ...] not read]. A layer is a Hash: "kind" always / attribute / if / auto
  # (an auto group, expanded against the image names when drawn), with
  # "image" (displayable source, nil: the formatted name), "group", "attr",
  # "default", "variant" and the if_all / if_any / if_not / when conditions;
  # an if layer holds "branches" [[condition or nil, source], ...].
  def self.parse_layered(lines)
    layers = []
    bad = []
    chain = nil
    line_tree(lines).each do |text, ln, kids|
      head_text = text.sub(/\s*:\z/, "")
      toks = screen_tokens(head_text)
      head = toks[0]
      chain = nil unless head == "elif" || head == "else"
      case head
      when "if", "elif", "else"
        if head == "if"
          chain = { "kind" => "if", "branches" => [] }
          layers.push(chain)
        end
        if chain.nil?
          bad.push([ln, "#{head} without if"])
        else
          br = { "image" => nil }
          kids.each { |t, l2, _| li_props(br, screen_tokens(t), l2, bad) }
          chain["branches"].push([head == "else" ? nil : head_text.sub(/\A(?:el)?if\s+/, ""), br["image"]])
          chain = nil if head == "else"
        end
      when "always"
        l = { "kind" => "always", "image" => nil }
        li_props(l, toks[1..], ln, bad)
        kids.each { |t, l2, _| li_props(l, screen_tokens(t), l2, bad) }
        layers.push(l)
      when "attribute"
        layers.push(li_attribute(toks[1..], kids, nil, {}, ln, bad))
      when "group"
        li_group(toks[1..], kids, ln, bad, layers)
      when "pass"
        nil
      else
        bad.push([ln, "#{text} not read"])
      end
    end
    [layers, bad]
  end

  # Lines as [text, line_no, children] trees by indentation.
  def self.line_tree(lines)
    root = []
    stack = [[-1, root]]
    lines.each do |ln, indent, text|
      next if text.empty?
      stack.pop while stack.last[0] >= indent
      node = [text, ln, []]
      stack.last[1].push(node)
      stack.push([indent, node[2]])
    end
    root
  end

  LI_CONDS = %w[if_all if_any if_not when variant].freeze

  def self.li_attribute(toks, kids, group, gprops, ln, bad)
    l = { "kind" => "attribute", "group" => group, "attr" => toks[0], "image" => nil, "default" => false }
    gprops.each { |k, v| l[k] = v }
    li_props(l, toks[1..], ln, bad)
    kids.each do |t, l2, k2|
      li_props(l, screen_tokens(t.sub(/\s*:\z/, "")), l2, bad)
      k2.each { |t3, l3, _| bad.push([l3, "#{t3} not read"]) }
    end
    l
  end

  def self.li_group(toks, kids, ln, bad, layers)
    g = { "multiple" => toks[0] == "multiple" }
    name = g["multiple"] ? nil : toks[0]
    li_props(g, toks[1..], ln, bad)
    attrs = []
    kids.each do |t, l2, k2|
      tt = screen_tokens(t.sub(/\s*:\z/, ""))
      if tt[0] == "attribute"
        attrs.push([tt[1..], k2, l2])
      else
        li_props(g, tt, l2, bad)
      end
    end
    gname = g["multiple"] ? nil : name
    gprops = {}
    LI_CONDS.each { |k| gprops[k] = g[k] if g.key?(k) }
    attrs.each { |tt, k2, l2| layers.push(li_attribute(tt, k2, gname, gprops, l2, bad)) }
    layers.push({ "kind" => "auto", "group" => gname, "variant" => g["variant"] }) if g["auto"]
  end

  # One line's words into layer l: flags, conditions, the displayable;
  # a transform property (or anything else) is logged as not applied.
  def self.li_props(l, toks, ln, bad)
    i = 0
    while i < toks.size
      t = toks[i]
      if %w[default auto multiple].include?(t)
        l[t] = true
        i += 1
      elsif t == "null"
        l["image"] = "Null()"
        i += 1
      elsif t == "when"
        expr, i = li_when(toks, i + 1)
        l["when"] = l["when"].nil? ? expr : "(#{l['when']}) and (#{expr})"
      elsif LI_CONDS.include?(t) && i + 1 < toks.size
        l[t] = t == "variant" ? (literal_of(toks[i + 1]) || toks[i + 1]) : toks[i + 1]
        i += 2
      elsif t.start_with?('"', "'") || t.include?("(")
        bad.push([ln, "second displayable #{t} ignored"]) unless l["image"].nil?
        l["image"] = t if l["image"].nil?
        i += 1
      elsif i + 1 < toks.size && t.match?(/\A[A-Za-z_]\w*\z/)
        bad.push([ln, "#{t} #{toks[i + 1]} not applied"])
        i += 2
      else
        bad.push([ln, "#{t} not read"])
        i += 1
      end
    end
  end

  # A `when` expression's words from toks[i]: operands joined by and / or,
  # each behind any number of `not`. [source, index past it].
  def self.li_when(toks, i)
    out = []
    while i < toks.size
      while toks[i] == "not"
        out.push("not")
        i += 1
      end
      break if i >= toks.size
      out.push(toks[i])
      i += 1
      break unless toks[i] == "and" || toks[i] == "or"
      out.push(toks[i])
      i += 1
    end
    [out.join(" "), i]
  end

  # A `when` expression (attribute names, and, or, not, parentheses)
  # against the attribute set.
  def self.when_holds?(src, attrs)
    toks = src.gsub("(", " ( ").gsub(")", " ) ").split
    when_or(toks, 0, attrs)[0]
  end

  def self.when_or(t, i, attrs)
    v, i = when_and(t, i, attrs)
    while t[i] == "or"
      r, i = when_and(t, i + 1, attrs)
      v ||= r
    end
    [v, i]
  end

  def self.when_and(t, i, attrs)
    v, i = when_not(t, i, attrs)
    while t[i] == "and"
      r, i = when_not(t, i + 1, attrs)
      v &&= r
    end
    [v, i]
  end

  def self.when_not(t, i, attrs)
    if t[i] == "not"
      v, i = when_not(t, i + 1, attrs)
      return [!v, i]
    end
    if t[i] == "("
      v, i = when_or(t, i + 1, attrs)
      return [v, i + 1]
    end
    [attrs.include?(t[i]), i + 1]
  end

  # The layers with each auto group's attributes added: images named
  # <image>_<group>[_<variant>]_<attribute> the group does not list.
  def self.layered_layers(project, name, li)
    return li unless li.any? { |l| l["kind"] == "auto" }
    names = image_names(project).sort
    out = []
    li.each do |l|
      if l["kind"] != "auto"
        out.push(l)
        next
      end
      seen = out.select { |a| a["kind"] == "attribute" && a["group"] == l["group"] }.map { |a| a["attr"] }
      pat = [name.gsub(" ", "_"), l["group"], l["variant"]].compact.join("_") + "_"
      names.each do |n|
        next unless n.start_with?(pat)
        rest = n[pat.size..]
        next if rest.empty? || rest.include?(" ") || seen.include?(rest)
        seen.push(rest)
        out.push({ "kind" => "attribute", "group" => l["group"], "attr" => rest, "image" => n, "default" => false })
      end
    end
    out
  end

  def self.layered_banned(layers, attrs)
    banned = []
    attrs.each do |a|
      groups = layers.select { |l| l["kind"] == "attribute" && l["attr"] == a && !l["group"].nil? }.map { |l| l["group"] }
      layers.each do |l|
        banned.push(l["attr"]) if l["kind"] == "attribute" && groups.include?(l["group"]) && l["attr"] != a
      end
    end
    banned.uniq
  end

  # LayeredImage._choose_attributes: the required ones plus the optional
  # ones no required one bans; nil on a conflict or an unknown attribute.
  def self.layered_choose(project, name, li, req, opt)
    layers = layered_layers(project, name, li)
    avail = layers.select { |l| l["kind"] == "attribute" }.map { |l| l["attr"] }
    banned = layered_banned(layers, req)
    return nil if req.any? { |a| banned.include?(a) }
    rv = req + opt.select { |a| avail.include?(a) && !req.include?(a) && !banned.include?(a) }
    rv.all? { |a| avail.include?(a) } ? rv : nil
  end

  # The layers drawn for attrs: defaults fill groups attrs leave open, then
  # every layer whose conditions hold, in statement order.
  def self.layered_spec(project, name, li, attrs, depth)
    layers = layered_layers(project, name, li)
    known = layers.select { |l| l["kind"] == "attribute" }.map { |l| l["attr"] }
    unknown = attrs.reject { |a| known.include?(a) }
    return [:unsupported, "layeredimage #{name}: unknown attribute #{unknown.join(' ')}"] unless unknown.empty?
    banned = layered_banned(layers, attrs)
    clash = attrs.select { |a| banned.include?(a) }
    return [:unsupported, "layeredimage #{name}: #{clash.join(', ')} conflict"] unless clash.empty?
    full = attrs.dup
    layers.each do |l|
      next unless l["kind"] == "attribute" && l["default"] && !banned.include?(l["attr"]) && !full.include?(l["attr"])
      full.push(l["attr"])
    end
    parts = []
    layers.each do |l|
      next unless layer_holds?(l, full)
      case l["kind"]
      when "always"
        sp = li_image(project, l["image"], depth)
        parts.push(sp) unless sp.nil?
      when "attribute"
        next unless full.include?(l["attr"])
        src = l["image"] || [name.gsub(" ", "_"), l["group"], l["variant"], l["attr"]].compact.join("_")
        sp = li_image(project, src, depth)
        parts.push(sp) unless sp.nil?
      when "if"
        parts.push([:choose, l["branches"].map { |c, s| [c, li_image(project, s, depth) || [:layers, []]] }])
      end
    end
    [:layers, parts]
  end

  def self.layer_holds?(l, attrs)
    return false if !l["when"].nil? && !when_holds?(l["when"], attrs)
    return false unless li_list(l["if_all"]).all? { |a| attrs.include?(a) }
    any = li_list(l["if_any"])
    return false unless any.empty? || any.any? { |a| attrs.include?(a) }
    li_list(l["if_not"]).none? { |a| attrs.include?(a) }
  end

  def self.li_list(src)
    return [] if src.nil?
    v = Expr.value(src, {})
    v.is_a?(Array) ? v : [v]
  end

  # A layer's displayable; nil for Null(), which draws nothing.
  def self.li_image(project, src, depth)
    return [:unsupported, "layer without a displayable"] if src.nil?
    return nil if src.strip == "Null()"
    displayable_spec(project, src, depth + 1)
  end

  # ---- transforms -----------------------------------------------------------

  # "t(0.2, a=1)" -> ["t", "0.2, a=1"]; any other name -> [name, nil].
  def self.transform_call(text)
    m = text.match(/\A([A-Za-z_]\w*)\s*\((.*)\)\z/m)
    m.nil? ? [text, nil] : [m[1], m[2]]
  end
end

class RenpyVN
  class PlayScene
    private

    def image_names
      @image_names ||= Renpy.image_names(@project)
    end

    # The image shown under tag, or nil. A sprite restored from a save or a
    # rollback knows only its rel: a file's basename is the name Ren'Py
    # gives a file image.
    def shown_name(tag)
      return nil unless @shown.key?(tag)
      rel = @shown_rel[tag].to_s
      known = (@shown_names || {})[tag]
      return known[0] if !known.nil? && known[1] == rel
      rel.start_with?("image:") ? rel[6..] : rel.split("/").last.to_s.sub(/\.[^.]*\z/, "").downcase
    end

    # The name a show displays: with its tag showing (or layered), the
    # asked attributes replace the shown ones (Renpy.resolve_attributes).
    def show_name(name, tag)
      # `show expression "x.png"` names a file, not attributes.
      return name if @show_exact || name.include?('"') || name.include?("'")
      cur = shown_name(tag)
      words = name.split[1..]
      return name if cur.nil? && @project.layered[tag].nil?
      got = Renpy.resolve_attributes(@project, image_names, tag, words, cur)
      if got.nil?
        $stderr.puts "[RENPY] show: no image of #{tag} has #{words.join(' ')}#{cur.nil? ? '' : ' with ' + cur}"
        return name
      end
      $stderr.puts "[RENPY-ATTR] #{cur || tag} -> #{got}" if got != (cur || name)
      got
    end

    # Bookkeeping after show_sprite put an image on tag's sprite.
    def note_shown(tag, name, rel, spec, spr)
      @shown_names ||= {}
      @shown_names[tag] = [name, rel]
      start_anim(tag, spec, spr)
      rot = spec[0] == :transform ? spec[2]["rotate"] : nil
      @turned ||= {}
      turn(spr, rot || 0.0) if !rot.nil? || @turned[tag]
      @turned[tag] = !rot.nil?
    end

    # Ren'Py turns clockwise about the image centre; RGSS's angle is
    # counter-clockwise about (ox, oy), which this backend uses as the pivot
    # only, not as a position offset.
    def turn(spr, deg)
      b = spr.bitmap
      spr.ox = b.width / 2
      spr.oy = b.height / 2
      spr.angle = -deg
    end

    # A say's attributes, `with` and line: see Renpy.say_attributes.
    def say_with(s, text)
      ch = speaker_of(s.who)
      @side_words = nil
      attrs, temp, trans = s.attrs
      snap_old if !trans.nil? && @trans_old.nil? && blend?(trans)
      say_image(ch, s.who, attrs, temp) unless s.attrs.nil? || (attrs.empty? && temp.empty?)
      show_say(ch, text)
      start_transition(trans) unless trans.nil?
    end

    # The speaker's image tag takes the attributes when it is showing; the
    # side image follows them either way. Temporary (@) ones last one line.
    def say_image(ch, who, attrs, temp)
      tag = ch[:image]
      if tag.nil?
        $stderr.puts "[RENPY] say: #{who} has no image tag; attributes #{(attrs + temp).join(' ')} ignored"
        return
      end
      @say_attrs ||= {}
      cur = shown_name(tag)
      if cur.nil?
        @say_attrs[tag] = attrs unless attrs.empty?
        @side_words = (@say_attrs[tag] || []) + temp
        $stderr.puts "[RENPY-ATTR] #{tag} not shown; side image takes #{@side_words.join(' ')}"
        return
      end
      perm = attrs.empty? ? cur : resolve_or_log(tag, attrs, cur)
      line = temp.empty? ? perm : resolve_or_log(tag, temp, perm)
      show_sprite(line) if line != cur
      @temp_back = [tag, perm] if line != perm
    end

    def resolve_or_log(tag, words, cur)
      got = Renpy.resolve_attributes(@project, image_names, tag, words, cur)
      $stderr.puts "[RENPY] say: no image of #{tag} has #{words.join(' ')} with #{cur}; kept" if got.nil?
      got || cur
    end

    # Puts back what a line's temporary attributes replaced.
    def end_say_attrs
      @side_words = nil
      back = @temp_back
      return if back.nil?
      @temp_back = nil
      return if shown_name(back[0]).nil?
      $stderr.puts "[RENPY-ATTR] #{back[0]} temporary attributes end -> #{back[1]}"
      @show_exact = true
      show_sprite(back[1])
      @show_exact = false
    end

    # The side image for tag: `side tag ...` with the most of the tag's
    # current attributes, else the first one by name.
    def side_image_for(tag)
      words = @side_words
      if words.nil?
        cur = shown_name(tag)
        words = cur.nil? ? ((@say_attrs || {})[tag] || []) : cur.split[1..]
      end
      sides = image_names.select { |k| k == "side #{tag}" || k.start_with?("side #{tag} ") }
      Renpy.choose_image(sides, "side", [tag], words) || sides.sort[0]
    end

    # ---- ATL images and transform extras ------------------------------------

    def start_anim(tag, spec, spr)
      @anims ||= {}
      @anims.delete(tag)
      return unless spec[0] == :atl
      b = spr.bitmap
      player = Renpy::ATL.new(spec[2], "#{spec[1]} (image)", RGSS::Graphics.width, RGSS::Graphics.height, b.width, b.height)
      steps = spec[2].any? { |i| i[0] == :set || i[0] == :interp }
      n = spec[2].count { |i| i[0] == :child }
      $stderr.puts "[RENPY-ANIM] #{spec[1]}: #{n} frames#{steps ? '; its property steps are not applied' : ''}"
      player.advance(0.0)
      # The first frame is the bitmap show_sprite drew.
      player.take_child
      @anims[tag] = [player, spr]
    end

    def tick_anims
      return if @anims.nil? || @anims.empty?
      @anims.keys.each do |tag|
        player, spr = @anims[tag]
        unless @shown[tag].equal?(spr)
          @anims.delete(tag)
          next
        end
        player.advance(Renpy::ATL::FRAME) unless player.done?
        src = player.take_child
        swap_child(spr, src, tag, player.children) unless src.nil?
      end
    end

    # rotate, crop and displayable steps of a transform's ATL player.
    def apply_atl_extra(spr, player)
      _, _, _, _, rot, crop = player.sprite
      turn(spr, rot) unless rot.nil?
      spr.src_rect = RGSS::Rect.new(crop[0], crop[1], crop[2], crop[3]) unless crop.nil?
      src = player.take_child
      swap_child(spr, src, "transform", player.children) unless src.nil?
    end

    # Frames are drawn once and kept, so a repeating animation only swaps
    # bitmaps; the first pass through it is logged.
    def swap_child(spr, src, label, n)
      @child_bmps ||= {}
      bmp = @child_bmps[src]
      if bmp.nil?
        spec = Renpy.displayable_spec(@project, src, 0)
        bad = Renpy.image_unsupported(spec)
        unless bad.nil?
          $stderr.puts "[RENPY] ATL #{label}: #{src.inspect}: #{bad} not supported; frame kept"
          return
        end
        bmp = build_image(spec, RGSS::Graphics.width, RGSS::Graphics.height)
        @child_bmps[src] = bmp
        $stderr.puts "[RENPY-ANIM] #{label} frame #{n}: #{src}"
      end
      spr.bitmap = bmp
    rescue StandardError => e
      $stderr.puts "[RENPY] ATL #{label}: #{src.inspect} failed to load: #{e.message}"
    end

    # A built-in, an ATL name, or a call of a parameterised one.
    def transform_known?(t)
      Renpy::TRANSFORMS.key?(t) || @project.transforms.key?(Renpy.transform_call(t)[0])
    end

    # The bound, expanded instructions for an `at` entry: `t(0.2, a=1)`'s
    # arguments evaluate in the store.
    def transform_instrs(t)
      name, args = Renpy.transform_call(t)
      pos = []
      kw = {}
      Renpy.split_args(args.to_s).each do |a|
        m = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)
        if m.nil?
          pos.push(Renpy::Expr.value(a, @store))
        else
          kw[m[1]] = Renpy::Expr.value(m[2], @store)
        end
      end
      Renpy::ATL.expand(Renpy::ATL.bind(@project.transforms[name], pos, kw, name), @project.transforms)
    end

    # ---- layered images --------------------------------------------------------

    # Layers drawn at the top-left of one bitmap as large as the largest.
    def build_layers(spec, w, h)
      parts = []
      spec[1].each do |p|
        sub = p[0] == :choose ? layer_choice(p) : p
        parts.push(build_image(sub, w, h)) unless sub.nil?
      end
      bw = 1
      bh = 1
      parts.each do |b|
        bw = b.width if b.width > bw
        bh = b.height if b.height > bh
      end
      out = RGSS::Bitmap.new(bw, bh)
      parts.each do |b|
        out.blt(0, 0, b, RGSS::Rect.new(0, 0, b.width, b.height))
        b.dispose
      end
      out
    end

    # The first branch of a layer's if/elif/else whose condition holds now.
    def layer_choice(p)
      p[1].each do |cond, sp|
        return sp if cond.nil? || holds?(cond)
      end
      nil
    end

    # Transform crop: a Float is a fraction of the child, an Integer pixels.
    def crop_bitmap(src, q)
      dims = [src.width, src.height]
      px = []
      4.times { |i| px.push(q[i].is_a?(Float) ? (q[i] * dims[i % 2]).round : q[i]) }
      out = RGSS::Bitmap.new(px[2] < 1 ? 1 : px[2], px[3] < 1 ? 1 : px[3])
      out.blt(0, 0, src, RGSS::Rect.new(px[0], px[1], px[2], px[3]))
      src.dispose
      out
    end
  end
end
