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

  # A say with image attributes, a `with` clause or an expression speaker
  # -- `e happy "Hi"`, `e @ sad "Hi"`, `e "Hi" with dissolve`,
  # `store.e "Hi"`, `cast[0] "Hi"` -- as [who, text, attrs] (see
  # say_attrs_of, with a say's argument list fourth); nil for any other line.
  def self.say_attributes(line)
    one = line.match(/\A\s*("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')(?:\s+with\s+(.+?))?\s*\z/m)
    return one[2].nil? ? nil : [nil, unquote(one[1]), say_attrs_of([], [], one[2])] unless one.nil?
    e = say_who_end(line)
    return nil if e.nil?
    who = line[0...e].strip
    return nil if SAY_KEYWORDS.include?(who[/\A[A-Za-z_]\w*/].to_s)
    m = line[e..].match(/\A([^"']*?)\s*("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')(?:\s+with\s+(.+?))?\s*\z/m)
    return nil if m.nil?
    attrs = []
    temp = nil
    m[1].gsub("@", " @ ").split.each do |w|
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

  # End of a say's speaker, Ren'Py's say_expression (lexer.simple_expression
  # without operators): a name, string, number or bracketed group, then any
  # `.name` and bracketed groups; nil when the line starts with none.
  def self.say_who_end(s)
    i = s[/\A\s*/].size
    c = s[i]
    if c == '"' || c == "'"
      i = interp_string_end(s, i)
    elsif c == "(" || c == "[" || c == "{"
      i = bracket_end(s, i)
    else
      w = s[i..][/\A(?:[A-Za-z_]\w*|\d+(?:\.\d*)?)/]
      return nil if w.nil?
      i += w.size
    end
    until i.nil?
      j = i + s[i..][/\A\s*/].size
      if s[j] == "."
        w = s[(j + 1)..][/\A\s*[A-Za-z_]\w*/]
        return nil if w.nil?
        i = j + 1 + w.size
      elsif s[j] == "(" || s[j] == "[" || s[j] == "{"
        i = bracket_end(s, j)
      else
        break
      end
    end
    i
  end

  # A say's who that is an expression to evaluate, not a plain name or a
  # literal string.
  def self.expr_who?(who)
    !who.nil? && !who.match?(/\A[A-Za-z_]\w*\z/) && literal_of(who).nil?
  end

  # Index past the bracket opening at i and its match, skipping strings;
  # nil when it does not close.
  def self.bracket_end(s, i)
    depth = 0
    while i < s.size
      c = s[i]
      if c == '"' || c == "'"
        i = interp_string_end(s, i)
        return nil if i.nil?
        next
      end
      depth += 1 if c == "(" || c == "[" || c == "{"
      depth -= 1 if c == ")" || c == "]" || c == "}"
      i += 1
      return i if depth == 0
    end
    nil
  end

  # [attributes, temporary attributes, with expression or nil]; nil when
  # the say has none of them.
  def self.say_attrs_of(attrs, temp, with)
    attrs.empty? && temp.empty? && with.nil? ? nil : [attrs, temp, with]
  end

  # Ren'Py's choose_image: among names of tag, those whose attributes are
  # all required or optional and include every required one, keeping the
  # ones with the most attributes.
  def self.image_matches(names, tag, required, optional)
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
    matches
  end

  # The single best match; nil when none fits or several tie, as Ren'Py's
  # choose_image does without an exception name.
  def self.choose_image(names, tag, required, optional)
    m = image_matches(names, tag, required, optional)
    m.size == 1 ? m[0] : nil
  end

  # The image a tag shows when words (attributes, `-x` removing one) are
  # asked of it while current (nil: none) is its shown or remembered name:
  # an image named exactly so wins, else the asked ones are required, the
  # current ones optional. A layered image takes any attribute set its
  # groups allow. nil when nothing fits, or when several do (Ren'Py raises
  # then) with the candidates pushed onto ambiguous.
  def self.resolve_attributes(project, names, tag, words, current, ambiguous = nil)
    li = project.layered[tag]
    exact = ([tag] + words).join(" ")
    return exact if li.nil? && names.include?(exact)
    neg = words.select { |w| w.start_with?("-") }.map { |w| w[1..] }
    req = words.reject { |w| w.start_with?("-") }
    opt = current.nil? ? [] : current.split[1..].reject { |a| neg.include?(a) || req.include?(a) }
    if li.nil?
      m = image_matches(names, tag, req, opt)
      return m[0] if m.size == 1
      m.each { |n| ambiguous.push(n) } unless ambiguous.nil?
      return nil
    end
    got = layered_choose(project, tag, li, req, opt)
    got.nil? ? nil : ([tag] + got).join(" ")
  end

  # Ren'Py's error text for an ambiguous show.
  def self.ambiguous_message(name, matches)
    "Showing '#{name}' is ambiguous, possible images include: #{matches.join(', ')}"
  end

  # Ren'Py's rotate_pad box: the side of the square a w x h child turns in.
  def self.rotate_box(w, h)
    Math.sqrt(w * w + h * h)
  end

  # [w, h] of the box a w x h child turned deg clockwise is drawn in: the
  # rotate_pad square, or with pad false the turned corners' bounding box
  # (accelerator.pyx's transform_render).
  def self.rotate_extent(w, h, deg, pad)
    return [rotate_box(w, h), rotate_box(w, h)] if pad
    r = deg * Math::PI / 180.0
    c = Math.cos(r).abs
    s = Math.sin(r).abs
    [w * c + h * s, w * s + h * c]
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
      first = Renpy::ATL.first_child(instrs)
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
    gprops["place"] = g["place"] if g.key?("place")
    attrs.each { |tt, k2, l2| layers.push(li_attribute(tt, k2, gname, gprops, l2, bad)) }
    layers.push({ "kind" => "auto", "group" => gname, "variant" => g["variant"] }) if g["auto"]
  end

  # The transform properties a layer is drawn by; pos and offset are pairs.
  LI_PLACE = %w[xpos ypos xoffset yoffset alpha zoom xzoom yzoom].freeze

  # l["place"] with property t = the number(s) src reads as; false when
  # src is anything else.
  def self.li_place(l, t, src)
    v = Expr.value(src, {})
    pair = t == "pos" || t == "offset"
    return false unless pair ? v.is_a?(Array) && v.size == 2 && v.all? { |n| n.is_a?(Numeric) } : v.is_a?(Numeric)
    place = (l["place"] || {}).dup
    if pair
      place["x#{t}"] = v[0]
      place["y#{t}"] = v[1]
    else
      place[t] = v
    end
    l["place"] = place
    true
  rescue ExprError
    false
  end

  # sp drawn by a layer's properties: scaled and faded as a Transform,
  # then [:place, spec, properties] for build_layers to position.
  def self.li_placed(sp, place)
    return sp if sp.nil? || place.nil?
    look = {}
    %w[alpha zoom xzoom yzoom].each { |k| look[k] = place[k].to_f if place.key?(k) }
    sp = [:transform, sp, look, []] unless look.empty?
    %w[xpos ypos xoffset yoffset].any? { |k| place.key?(k) } ? [:place, sp, place] : sp
  end

  # One line's words into layer l: flags, conditions, the displayable and
  # the LI_PLACE properties; any other property is logged as not applied.
  def self.li_props(l, toks, ln, bad)
    i = 0
    while i < toks.size
      t = toks[i]
      if (LI_PLACE.include?(t) || t == "pos" || t == "offset") && i + 1 < toks.size && li_place(l, t, toks[i + 1])
        i += 2
        next
      end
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
        sp = li_placed(li_image(project, l["image"], depth), l["place"])
        parts.push(sp) unless sp.nil?
      when "attribute"
        next unless full.include?(l["attr"])
        src = l["image"] || [name.gsub(" ", "_"), l["group"], l["variant"], l["attr"]].compact.join("_")
        sp = li_placed(li_image(project, src, depth), l["place"])
        parts.push(sp) unless sp.nil?
      when "if"
        parts.push([:choose, l["branches"].map { |c, s| [c, li_placed(li_image(project, s, depth), l["place"]) || [:layers, []]] }])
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

    # The name a show displays: with its tag showing, remembered from a say
    # (or layered), the asked attributes replace those
    # (Renpy.resolve_attributes). nil skips an ambiguous show.
    def show_name(name, tag)
      # `show expression "x.png"` names a file, not attributes.
      return name if @show_exact || name.start_with?("expression ") || name.include?('"') || name.include?("'")
      shown = shown_name(tag)
      mem = shown.nil? ? (@say_attrs || {})[tag] : nil
      cur = mem.nil? ? shown : ([tag] + mem).join(" ")
      words = name.split[1..]
      amb = []
      got = Renpy.resolve_attributes(@project, image_names, tag, words, cur, amb)
      unless amb.empty?
        $stderr.puts "[RENPY] show: #{Renpy.ambiguous_message(name, amb)}; not shown"
        return nil
      end
      # A name the image list lacks may still resolve (Renpy.image_spec).
      return name if got.nil? && cur.nil? && @project.layered[tag].nil?
      if got.nil?
        $stderr.puts "[RENPY] show: no image of #{tag} has #{words.join(' ')}#{cur.nil? ? '' : ' with ' + cur}"
        return name
      end
      from = mem.nil? ? shown || tag : "#{tag} (remembered #{mem.join(' ')})"
      $stderr.puts "[RENPY-ATTR] #{from} -> #{got}" if got != (shown || name)
      got
    end

    # Bookkeeping after show_sprite put an image on tag's sprite.
    def note_shown(tag, name, rel, spec, spr)
      @shown_names ||= {}
      @shown_names[tag] = [name, rel]
      start_anim(tag, spec, spr)
      note_turned(tag, spec, spr)
      note_widget(tag, spec, spr)
    end

    # A rotated image Transform turns its sprite; @turned[tag] keeps
    # [degrees, rotate_pad] for placing it (nil: not rotated).
    def note_turned(tag, spec, spr)
      rot = spec[0] == :transform ? spec[2]["rotate"] : nil
      @turned ||= {}
      turn(spr, rot || 0.0) if !rot.nil? || @turned[tag]
      @turned[tag] = rot.nil? ? nil : [rot, spec[2]["rotate_pad"] != false]
    end

    # A sprite restored from a save or a rollback turns as its image does.
    def restore_turned(tag, rel, spr)
      return unless rel.start_with?("image:")
      spec = Renpy.image_spec(@project, rel[6..])
      return if spec.nil?
      note_turned(tag, spec, spr)
      note_widget(tag, spec, spr)
    end

    # Top-left of tag's sprite placed by a built-in transform. A rotated
    # image is placed by its rotate box (Renpy.rotate_extent), turning
    # about its centre in the box's middle.
    def place_turned(tag, t, b, w, h)
      return Renpy.place(t, b.width, b.height, w, h) if (@turned || {})[tag].nil?
      bw, bh = placed_size(tag, b)
      x, y = Renpy.place(t, bw, bh, w, h)
      [(x + (bw - b.width) / 2.0).round, (y + (bh - b.height) / 2.0).round]
    end

    # The size align fractions place tag's sprite by: its rotate box when
    # turned, else the bitmap.
    def placed_size(tag, b)
      tn = (@turned || {})[tag]
      return [b.width, b.height] if tn.nil?
      Renpy.rotate_extent(b.width, b.height, tn[0], tn[1])
    end

    # Ren'Py turns clockwise about the image centre; RGSS's angle is
    # counter-clockwise about (ox, oy), which this backend uses as the pivot
    # only, not as a position offset.
    def turn(spr, deg, size = nil)
      size ||= [spr.bitmap.width, spr.bitmap.height]
      spr.ox = (size[0] / 2).to_i
      spr.oy = (size[1] / 2).to_i
      spr.angle = -deg
    end

    # A say whose who is an expression (`store.e`, `cast[0]`): its value
    # speaks, a Character as itself and any other value as its str();
    # logged when what it resolves to changes.
    def expr_speaker(who)
      v = Renpy::Expr.value(who, @store)
      if v.is_a?(Renpy::PyRef) && v.character?
        ch = character_speaker(v)
      elsif v.nil?
        $stderr.puts "[RENPY-SPEAKER] #{who} is None; the narrator speaks"
        return define_speaker(nil)
      else
        ch = { name: Renpy::Expr.to_str(v), kind: "adv" }
      end
      @expr_logged ||= {}
      unless @expr_logged[who] == ch
        @expr_logged[who] = ch
        $stderr.puts "[RENPY-SPEAKER] expression #{who} -> #{ch[:name].inspect} kind=#{ch[:kind]}"
      end
      ch
    end

    # A say's attributes, `with` and line: see Renpy.say_attributes.
    def say_with(s, text)
      ch = speaker_of(s.who)
      @side_words = nil
      attrs, temp, trans, args = s.attrs
      snap_old if !trans.nil? && @trans_old.nil? && blend?(trans)
      say_image(ch, s.who, attrs, temp) unless s.attrs.nil? || (attrs.empty? && temp.empty?)
      show_say(ch, text)
      start_transition(trans) unless trans.nil?
      args.nil? || args.empty? ? true : say_waits?(args)
    end

    # A say's arguments go to the speaker: interact=False shows the line and
    # goes on; the others are the game's or the text style's.
    def say_waits?(args)
      opts = Renpy::Lexer.evaluate(Renpy::PyNative.new(:arguments, { src: args }), @store)[1]
      waits = !opts.key?("interact") || Renpy::Expr.truthy?(opts.delete("interact"))
      opts.each_key { |k| $stderr.puts "[RENPY-PY] say: #{k}= not applied" }
      return true if waits
      # Not waiting first: a {nw} line's reveal_done would run the script on.
      @waiting = false
      finish_reveal
      @say_stages = nil
      @say_wait = nil
      false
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
        mem = @say_attrs[tag]
        mem = side_attrs(tag, attrs, mem) unless attrs.empty?
        @say_attrs[tag] = mem unless mem.nil?
        @side_words = temp.empty? ? (mem || []) : side_attrs(tag, temp, mem)
        $stderr.puts "[RENPY-ATTR] #{tag} not shown; side image takes #{@side_words.join(' ')}"
        return
      end
      perm = attrs.empty? ? cur : resolve_or_log(tag, attrs, cur)
      line = temp.empty? ? perm : resolve_or_log(tag, temp, perm)
      show_sprite(line) if line != cur
      @temp_back = [tag, perm] if line != perm
    end

    def resolve_or_log(tag, words, cur)
      amb = []
      got = Renpy.resolve_attributes(@project, image_names, tag, words, cur, amb)
      if !amb.empty?
        $stderr.puts "[RENPY] say: #{Renpy.ambiguous_message(([tag] + words).join(' '), amb)}; kept #{cur}"
      elsif got.nil?
        $stderr.puts "[RENPY] say: no image of #{tag} has #{words.join(' ')} with #{cur}; kept"
      end
      got || cur
    end

    # The attributes a say leaves on a tag that is not shown (Ren'Py's
    # say_attributes_use_side_image): those of the side image they and
    # the remembered mem pick, else the asked ones.
    def side_attrs(tag, words, mem)
      sides = image_names.select { |k| k.split[0] == "side" }
      cur = mem.nil? ? nil : (["side", tag] + mem).join(" ")
      amb = []
      got = Renpy.resolve_attributes(@project, sides, "side", [tag] + words, cur, amb)
      $stderr.puts "[RENPY] say: #{Renpy.ambiguous_message((['side', tag] + words).join(' '), amb)}" unless amb.empty?
      got.nil? ? words.reject { |w| w.start_with?("-") } : got.split[2..]
    end

    # hide forgets a tag's attributes and rotation, as Ren'Py's predict_hide.
    def forget_tag(tag)
      @say_attrs.delete(tag) unless @say_attrs.nil?
      @turned.delete(tag) unless @turned.nil?
    end

    # scene (and a rollback or load) forgets every tag on the layer.
    def forget_scene
      @say_attrs = {}
      @turned = {}
      drop_hiding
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

    # A replacement can still be leaving when its successor is hidden.
    # Only a normal hide is cancelled by showing the same tag again, unless
    # show_cancels_hide is off.
    def hold_outgoing(tag, spr, player, event)
      return false if player.nil? || !player.event(event)
      @hiding ||= {}
      key = event == "hide" && player.cancels_hide? ? tag : player
      @hiding[key] = [spr, player, tag, event]
      apply_atl(spr, player)
      true
    end

    def tick_hiding
      @hiding.keys.each do |key|
        spr, player, tag, event = @hiding[key]
        apply_atl(spr, player.advance(Renpy::ATL::FRAME))
        next if player.hiding? && !player.done?
        drop_hiding(key)
        $stderr.puts "[RENPY-HIDE] #{tag}: on #{event} ended"
      end
    end

    def drop_hiding(key = nil)
      return if @hiding.nil?
      (key.nil? ? @hiding.keys : [key]).each do |t|
        e = @hiding.delete(t)
        e[0].dispose unless e.nil?
      end
    end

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

    # The player of an image under several transforms (pick_transform's list).
    def nest_player(tag, names, w, h, b, event)
      $stderr.puts "[RENPY-ATL] #{tag}: #{names.size} transforms, one in another"
      Renpy::Nest.new(names.map do |n|
        label = n.include?(":") ? "#{tag} (show block)" : "#{tag} #{n}"
        Renpy::ATL.new(layer_instrs(n), label, w, h, b.width, b.height, "topleft", event)
      end)
    end

    # The sprite as a Nest has it: its last pass as the sprite's own zoom,
    # angle, cut and colours, or left plain for the stage to draw where they
    # cannot do it; the passes before drawn to pictures.
    def apply_nest(spr, nest)
      src = nest.take_child
      swap_child(spr, src, "transform", nest.children) unless src.nil?
      base = nest_base(spr)
      return if base.nil?
      passes = nest.passes(base.width, base.height)
      last = passes.last
      pic = nest_picture(spr, base, passes[0...-1], nearest?(nest))
      tint = (@tinted || []).find { |r| r[0].equal?(spr) }
      spr.bitmap = pic unless spr.bitmap.equal?(pic) || (!tint.nil? && spr.bitmap.equal?(tint[3]) && tint[1].equal?(pic))
      w = last[:w]
      h = last[:h]
      map = Renpy::Stage.plane(last[:m], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0])
      flat = (map[0] * map[4] - map[1] * map[3]).abs < 1e-9
      up = nest.deep? || flat ? nil : Renpy::Stage.upright(map, w, h)
      nest.skewed = up.nil? && !flat
      cx, cy = up.nil? ? [w / 2.0, h / 2.0] : Renpy::Stage.point(map, w / 2.0, h / 2.0)
      spr.x = (cx - w / 2.0).round
      spr.y = (cy - h / 2.0).round
      spr.opacity = w < 1 || h < 1 || (flat && !nest.deep?) ? 0 : (nest.alpha * 255).round
      spr.zoom_x = up.nil? ? 1.0 : up[0]
      spr.zoom_y = up.nil? ? 1.0 : up[1]
      spr.mirror = up.nil? ? false : up[3]
      blend_sprite(spr, nest)
      deg = up.nil? ? 0.0 : up[2]
      turn(spr, deg, [w, h]) unless deg == 0 && (spr.angle || 0) == 0
      tint_sprite(spr, *last[:fx])
      crop_sprite(spr, last[:cut])
      take_contains(spr, nest)
    end

    # The image itself under the pictures a Nest and tint_sprite made of it.
    def nest_base(spr)
      b = spr.bitmap
      t = (@tinted || []).find { |r| r[0].equal?(spr) }
      b = t[1] if !t.nil? && b.equal?(t[3])
      r = (@nested || []).find { |q| q[0].equal?(spr) }
      !r.nil? && r[2].any? { |p| p[1].equal?(b) } ? r[1] : b
    end

    # The image through the passes, each on a picture kept until something
    # changes. A record is [sprite, image, [[key, picture, spare], ...]];
    # drawing goes to the spare, so what shows the picture sees a new one.
    def nest_picture(spr, base, passes, crisp)
      return base if passes.empty?
      @nested ||= []
      @nested.reject! { |r| r[0].disposed? }
      rec = @nested.find { |r| r[0].equal?(spr) }
      if rec.nil?
        rec = [spr, base, []]
        @nested.push(rec)
      end
      fresh = !rec[1].equal?(base) || moving_picture?(base)
      rec[1] = base
      src = base
      passes.each_with_index do |ps, i|
        pic = rec[2][i] ||= [nil, nil, nil]
        key = [ps[:fx], ps[:cut], ps[:w], ps[:h], ps[:m], ps[:bw], ps[:bh], crisp]
        sh = ps[:fx][2]
        if fresh || pic[0] != key || (!sh.nil? && sh[3])
          fresh = true
          out = pic[2]
          out = RGSS::Bitmap.new(ps[:bw], ps[:bh]) if out.nil? || out.width != ps[:bw] || out.height != ps[:bh]
          rec[2][i] = [key, out, pic[1]]
          draw_pass(out, src, ps, crisp)
        end
        src = rec[2][i][1]
      end
      src
    end

    def draw_pass(out, src, ps, crisp)
      from = src
      unless ps[:fx].all? { |v| v.nil? || v == 0 }
        from = ps[:fx][3].nil? ? RGSS::Bitmap.new(src.width, src.height) : RGSS::Bitmap.new(ps[:fx][3][0], ps[:fx][3][1])
        recolour(from, src, ps[:fx])
      end
      x, y = ps[:cut] || [0, 0]
      inv = Renpy::Stage.inverse(Renpy::Stage.plane(ps[:m], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]))
      if inv.nil? || ps[:w] < 1 || ps[:h] < 1
        out.clear
      else
        out._warp_blt(from, x, y, ps[:w].to_i, ps[:h].to_i, *inv, 0.5, 2.0, crisp)
      end
      from.dispose unless from.equal?(src)
    end

    def moving_picture?(b)
      !@movies.nil? && @movies.any? { |r| b.equal?(r[:bitmap]) }
    end

    # Every frame: a Nest at rest whose pictures are not (a movie, a shader
    # that reads the clock) is drawn again; update plays the others.
    def tick_nests
      return if @nested.nil? || @nested.empty?
      @atl.each do |tag, pl|
        next unless pl.is_a?(Renpy::Nest) && pl.done?
        r = @nested.find { |q| q[0].equal?(@shown[tag]) }
        next if r.nil? || r[2].empty?
        apply_nest(r[0], pl) if moving_picture?(r[1]) || r[2].any? { |p| !p[0][0][2].nil? && p[0][0][2][3] }
      end
    end

    # An additive picture (note_added) is as a transform inside the player's.
    def blend_sprite(spr, player)
      in_it = added(spr)
      blend = player.blend_type
      blend = Renpy::ATL.blend_type(in_it[1] || player.blend_mode, 1.0 - (1.0 - in_it[2]) * (1.0 - player.additive)) unless in_it.nil?
      spr.blend_type = blend unless (spr.blend_type || 0) == blend
      spr._nearest = nearest?(player)
    end

    # Whether a picture is scaled by whole pixels: its transform's `nearest`,
    # else config.nearest_neighbor.
    def nearest?(player)
      near = player.nil? ? nil : player.nearest
      near.nil? ? Renpy::Expr.truthy?(@store["config.nearest_neighbor"]) : near
    end

    # rotate, crop and displayable steps of a transform's ATL player.
    def apply_atl_extra(spr, player)
      _, _, _, _, rot, crop = player.sprite
      turn(spr, rot, player.picture) unless rot.nil?
      tint_sprite(spr, player.matrix, player.blur, Renpy::Shader.effect(player.shader, player.uniforms), player.layout)
      crop_sprite(spr, crop)
      src = player.take_child
      swap_child(spr, src, "transform", player.children) unless src.nil?
      take_contains(spr, player)
    end

    # crop [x, y, w, h] of the sprite's picture, or all of it once more.
    def crop_sprite(spr, crop)
      @cropped ||= []
      if !crop.nil?
        spr.src_rect = RGSS::Rect.new(crop[0], crop[1], crop[2], crop[3])
        unless @cropped.any? { |c| c.equal?(spr) }
          @cropped.reject! { |c| c.disposed? }
          @cropped.push(spr)
        end
      elsif !@cropped.empty? && @cropped.any? { |c| c.equal?(spr) }
        spr.src_rect = RGSS::Rect.new(0, 0, spr.bitmap.width, spr.bitmap.height)
        @cropped.reject! { |c| c.equal?(spr) }
      end
    end

    # matrixcolor, blur, shader and layout (ATL#layout): the sprite shows a
    # copy of its picture, laid out, blurred, drawn through the shader and
    # then put through the matrix. A record is [sprite, picture, [matrix,
    # blur, shader, layout], copy].
    def tint_sprite(spr, matrix, blur, shader = nil, layout = nil)
      m = matrix.nil? && blur <= 0 && shader.nil? && layout.nil? ? nil : [matrix, blur, shader, layout]
      @tinted ||= []
      return if m.nil? && @tinted.empty?
      @tinted.reject! do |r|
        r[3].dispose if r[0].disposed?
        r[0].disposed?
      end
      rec = @tinted.find { |r| r[0].equal?(spr) }
      src = !rec.nil? && spr.bitmap.equal?(rec[3]) ? rec[1] : spr.bitmap
      movie = src.nil? || @movies.nil? ? nil : @movies.find { |r| src.equal?(r[:bitmap]) }
      if m.nil? || src.nil?
        return if rec.nil?
        spr.bitmap = src if spr.bitmap.equal?(rec[3])
        rec[3].dispose
        @tinted.delete(rec)
        movie[:tint] = nil unless movie.nil?
        return
      end
      return if !rec.nil? && rec[1].equal?(src) && rec[2] == m
      copy = rec.nil? ? nil : rec[3]
      cw, ch = layout.nil? ? [src.width, src.height] : layout
      if copy.nil? || copy.width != cw || copy.height != ch
        copy.dispose unless copy.nil?
        copy = RGSS::Bitmap.new(cw, ch)
      end
      recolour(copy, src, m)
      # A movie's frames change under the copy: tick_movies redoes it.
      movie[:tint] = [copy, m] unless movie.nil?
      if rec.nil?
        what = !layout.nil? ? "tile and pan: a picture drawn #{cw}x#{ch}" : !shader.nil? ? "shader: a picture drawn through its shader" : (matrix.nil? ? "blur: a picture drawn blurred" : "matrixcolor: a picture drawn through its matrix")
        $stderr.puts "[RENPY-ATL] #{what}"
      end
      @tinted.delete(rec) unless rec.nil?
      @tinted.push([spr, src, m, copy])
      # Assigning a bitmap resets the sprite's source rectangle, which a
      # laid out picture does not share.
      unless layout.nil?
        spr.bitmap = copy
        return
      end
      box = spr.src_rect
      keep = [box.x, box.y, box.width, box.height]
      spr.bitmap = copy
      spr.src_rect = RGSS::Rect.new(keep[0], keep[1], keep[2], keep[3])
    end

    # src into copy: laid out by m[3], blurred by m[1], through the shader m[2] (Shader.effect)
    # and then through the matrix m[0]. A shader that cannot run is left out.
    def recolour(copy, src, m)
      unless m[3].nil?
        plain = m[0].nil? && m[1] <= 0 && m[2].nil?
        laid = plain ? copy : RGSS::Bitmap.new(copy.width, copy.height)
        laid.clear
        all = RGSS::Rect.new(0, 0, src.width, src.height)
        m[3][2].each { |x, y| laid.blt(x, y, src, all) }
        unless plain
          recolour(copy, laid, m[0, 3])
          laid.dispose
        end
        return
      end
      from = src
      if m[1] > 0
        copy._blur_blt(src, m[1])
        from = copy
      end
      sh = m[2]
      unless sh.nil?
        from = copy if painter.shade(copy, from, sh)
      end
      if !m[0].nil?
        copy._matrix_blt(from, *m[0])
      elsif !from.equal?(copy)
        copy.clear
        copy.blt(0, 0, src, RGSS::Rect.new(0, 0, src.width, src.height))
      end
    end

    # Every frame: the clock u_time reads, and each picture whose shader
    # reads it drawn again (a movie's is redrawn by tick_movies).
    def tick_shaders
      Renpy::Shader.tick
      return if @tinted.nil?
      @tinted.each do |r|
        sh = r[2][2]
        next if sh.nil? || !sh[3] || r[0].disposed?
        next if !@movies.nil? && @movies.any? { |mv| r[1].equal?(mv[:bitmap]) }
        recolour(r[3], r[1], r[2])
      end
    end

    # `contains` blocks: each is a transform of its own on a sprite of its
    # own, laid out in a box as big as its parent's `xysize`, else the
    # screen, and drawn through the parent's transforms, whose sprite stays
    # hidden. A record is [parent sprite, parent player, [[sprite, player],
    # ...], the stills an ATL transition's children pick from].
    def take_contains(spr, player)
      bodies = player.take_contains
      return if bodies.nil?
      @atl_kids ||= []
      drop_kids(spr)
      w, h = player.room
      kids = []
      bodies.each_with_index do |body, i|
        first = Renpy::ATL.first_child(body)
        k = @atl_pick.nil? ? RGSS::Sprite.new(@viewport) : RGSS::Sprite.new
        k.z = spr.z
        kid_child(k, first.nil? ? nil : first[1], @atl_pick)
        if k.bitmap.nil?
          $stderr.puts "[RENPY-ATL] contains block #{i + 1}: no displayable to draw"
          k.dispose
          next
        end
        pl = Renpy::ATL.new(body, "contains #{i + 1}", w, h, k.bitmap.width, k.bitmap.height, "topleft")
        kids.push([k, Renpy::Nest.new([pl], player)])
      end
      $stderr.puts "[RENPY-ATL] contains: #{kids.size} of #{bodies.size} children"
      rec = [spr, player, kids, @atl_pick]
      @atl_kids.push(rec)
      spr.visible = false
      place_kids(rec, 0.0)
    end

    def kid_child(k, src, pick)
      if src == :old || src == :new
        k.bitmap = pick[src == :old ? 0 : 1] unless pick.nil?
      elsif !src.nil?
        swap_child(k, src, "contains", 1)
      end
    end

    def place_kids(rec, dt)
      rec[2].each do |k, pl|
        pl.advance(dt) unless pl.done? && dt > 0
        src = pl.take_child
        kid_child(k, src, rec[3]) unless src.nil?
        @atl_pick = rec[3]
        apply_nest(k, pl)
        @atl_pick = nil
      end
    end

    # Every frame: the children play on; those of a sprite that is gone go.
    def tick_kids
      @atl_kids.dup.each do |rec|
        if rec[0].disposed?
          rec[2].each { |k, _| k.dispose }
          @atl_kids.delete(rec)
        else
          place_kids(rec, Renpy::ATL::FRAME)
        end
      end
    end

    # ---- video (RGSS.video_*: FFmpeg in the desktop program, nil elsewhere)

    # A Movie's bitmap, playing: [:movie] as Renpy.displayable_spec gives
    # it. A file that cannot be played shows its still, or nothing.
    def movie_bitmap(spec, w, h)
      rec = open_movie(spec[1], spec[3]["size"], nil, spec[3]["mask"])
      if rec.nil?
        $stderr.puts "[RENPY-MOVIE] #{spec[1]}: #{spec[2].nil? ? 'not drawn' : 'its still is shown'}"
        return spec[2].nil? ? RGSS::Bitmap.new(1, 1) : build_image(spec[2], w, h)
      end
      rec[:loop] = spec[3]["loop"]
      rec[:channel] = spec[3]["channel"] || "movie"
      rec[:sound] = movie_sprite_sound(rec)
      (@movies ||= []).push(rec)
      rec[:bitmap]
    end

    # Opens game/file: { handle:, bitmap: (its first frame, at size, or the
    # largest of its shape inside fit, or the video's own), rate: frames a
    # tick, acc:, path: }; nil, logged, when there is no decoder or it cannot
    # read the file. The decoder scales, so no sprite zoom is needed.
    def open_movie(file, size = nil, fit = nil, mask = nil)
      path = movie_file(file)
      info = path.nil? ? nil : RGSS.video_open(path)
      if info.nil?
        $stderr.puts "[RENPY-MOVIE] #{file}: #{path.nil? ? 'no such file' : 'no video decoder in this build, or not a video'}"
        return nil
      end
      handle, vw, vh, fps = info
      # A side mask is the right half of each frame; a mask file plays beside.
      vw /= 2 if mask == true
      if mask.is_a?(String)
        mpath = movie_file(mask)
        minfo = mpath.nil? ? nil : RGSS.video_open(mpath)
        $stderr.puts "[RENPY-MOVIE] #{file}: mask #{mask} not opened; drawn opaque" if minfo.nil?
        mask = minfo.nil? ? nil : minfo[0]
      end
      vw, vh = size unless size.nil?
      if !fit.nil? && vw > 0 && vh > 0
        zoom = [fit[0].to_f / vw, fit[1].to_f / vh].min
        vw = (vw * zoom).round
        vh = (vh * zoom).round
      end
      bitmap = RGSS::Bitmap.new(vw < 1 ? 1 : vw, vh < 1 ? 1 : vh)
      RGSS.video_frame(handle, bitmap, mask)
      $stderr.puts "[RENPY-MOVIE] #{file}: #{vw}x#{vh}, #{fps / 1000.0} frames a second#{mask.nil? ? '' : ', masked'}"
      { handle: handle, bitmap: bitmap, rate: fps / 1000.0 / Renpy::TRANSITION_FPS, acc: 0.0, path: path, file: file,
        mask: mask }
    end

    # Where game/file is on disk: itself, or a copy under save/ of the one
    # an archive holds, as the decoder reads files. nil when there is none.
    def movie_file(file)
      path = File.join(@project.dir, "game", file)
      return path if File.exist?(path)
      bytes = @project.read("game/#{file}")
      dir = File.join(@project.dir, SAVE_DIR)
      Dir.mkdir(dir) unless File.directory?(dir)
      out = File.join(dir, "movie-#{File.basename(file)}")
      File.open(out, "wb") { |f| f.write(bytes) } unless File.exist?(out) && File.size(out) == bytes.bytesize
      $stderr.puts "[RENPY-MOVIE] #{file}: from an archive, copied to #{SAVE_DIR}/#{File.basename(out)}"
      out
    # Renpy::Error: in no archive either. StandardError: the copy failed
    # (this mruby build defines no SystemCallError).
    rescue StandardError => e
      $stderr.puts "[RENPY-MOVIE] #{file}: #{e.message}"
      nil
    end

    # The frames one tick is due; false once the video has ended.
    def advance_movie(rec, loops)
      rec[:acc] += rec[:rate]
      # A stalled frame must not queue up a burst of decodes.
      rec[:acc] = 4.0 if rec[:acc] > 4.0
      while rec[:acc] >= 1.0
        rec[:acc] -= 1.0
        next if RGSS.video_frame(rec[:handle], rec[:bitmap], rec[:mask])
        return false unless loops && rewind_movie(rec) && RGSS.video_frame(rec[:handle], rec[:bitmap], rec[:mask])
      end
      true
    end

    # Back to the first frame, its mask and its sound with it.
    def rewind_movie(rec)
      return false unless RGSS.video_rewind(rec[:handle])
      RGSS.video_rewind(rec[:mask]) if rec[:mask].is_a?(Integer)
      RGSS::Audio.se_play(rec[:sound], movie_volume(rec[:channel])) if rec[:sound].is_a?(String)
      true
    end

    def close_movie(rec)
      RGSS.video_close(rec[:handle])
      RGSS.video_close(rec[:mask]) if rec[:mask].is_a?(Integer)
    end

    # A Movie's sound follows its channel's mixer: the one the channel was
    # registered with, and music for Ren'Py's own "movie" channel.
    def movie_volume(channel)
      mixer = (@channel_mixers || {})[channel] || (channel == "movie" ? "music" : Renpy.mixer_of(channel))
      (Renpy.mixer_gain(@store, mixer) * 100).round
    end

    # A Movie image's sound, on the SE channel at each pass: the WAV's path,
    # or nil for a silent video. Decoded once a file.
    def movie_sprite_sound(rec)
      @movie_wavs ||= {}
      unless @movie_wavs.key?(rec[:path])
        dir = File.join(@project.dir, SAVE_DIR)
        Dir.mkdir(dir) unless File.directory?(dir)
        wav = File.join(dir, "movie-#{File.basename(rec[:file])}.wav")
        @movie_wavs[rec[:path]] = RGSS.video_audio(rec[:path], wav) ? wav : nil
      end
      wav = @movie_wavs[rec[:path]]
      RGSS::Audio.se_play(wav, movie_volume(rec[:channel])) unless wav.nil?
      wav
    # StandardError: this mruby build defines no SystemCallError (CI).
    rescue StandardError => e
      $stderr.puts "[RENPY-MOVIE] #{rec[:file]}: sound not played: #{e.message}"
      nil
    end

    # The sprite now showing a movie's bitmap owns it (note_widget).
    def note_movie(spr)
      return if @movies.nil?
      @movies.each { |rec| rec[:spr] = spr if rec[:spr].nil? && spr.bitmap.equal?(rec[:bitmap]) }
    end

    # Every frame: each movie plays on, and one whose sprite is gone, shows
    # another image or never got a sprite is closed.
    def tick_movies
      @movies.dup.each do |rec|
        spr = rec[:spr]
        rec[:idle] = spr.nil? ? rec[:idle].to_i + 1 : 0
        tint = rec[:tint]
        shows = spr.nil? || spr.disposed? ? false : (spr.bitmap.equal?(rec[:bitmap]) || (!tint.nil? && spr.bitmap.equal?(tint[0])))
        if rec[:idle] > 1 || (!spr.nil? && !shows)
          close_movie(rec)
          rec[:bitmap].dispose
          @movies.delete(rec)
          $stderr.puts "[RENPY-MOVIE] #{rec[:file]}: closed"
          next
        elsif !rec[:done] && !advance_movie(rec, rec[:loop])
          rec[:done] = true
          $stderr.puts "[RENPY-MOVIE] #{rec[:file]}: ended on its last frame"
        end
        recolour(tint[0], rec[:bitmap], tint[1]) unless tint.nil? || tint[0].disposed?
      end
    end

    # renpy.movie_cutscene(filename, delay=None, loops=0): the video over
    # the whole screen, its sound on the ME channel, until it ends, the
    # delay passes or the player confirms. True while it waits.
    def start_cutscene(args, scope)
      pos, kw = Renpy.transition_args(args.join(", "))
      file = Renpy::Expr.value(kw["filename"] || pos[0] || "None", scope)
      loops = Renpy::Expr.value(kw["loops"] || pos[2] || "0", scope)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      rec = file.is_a?(String) ? open_movie(file, nil, [w, h]) : nil
      if rec.nil?
        $stderr.puts "[RENPY-MOVIE] renpy.movie_cutscene(#{args.join(', ')}): skipped"
        return false
      end
      plate = RGSS::Sprite.new
      plate.bitmap = RGSS::Bitmap.new(w, h)
      plate.bitmap.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
      plate.z = TRANSITION_Z - 3
      spr = RGSS::Sprite.new
      spr.bitmap = rec[:bitmap]
      spr.z = TRANSITION_Z - 2
      spr.x = (w - rec[:bitmap].width) / 2
      spr.y = (h - rec[:bitmap].height) / 2
      rec[:plate] = plate
      rec[:spr] = spr
      rec[:loops] = loops.is_a?(Integer) ? loops : 0
      rec[:sound] = movie_sound(rec[:path])
      @cutscene = rec
      run_pause((kw["delay"] || pos[1] || "None"), "movie #{file}", false, scope)
      true
    end

    # The video's sound, playing on the ME channel; false without any.
    def movie_sound(path)
      dir = File.join(@project.dir, SAVE_DIR)
      Dir.mkdir(dir) unless File.directory?(dir)
      wav = File.join(dir, "movie.wav")
      return false unless RGSS.video_audio(path, wav)
      RGSS::Audio.me_play(wav, (Renpy.mixer_gain(@store, "music") * 100).round)
      true
    # StandardError: this mruby build defines no SystemCallError (CI).
    rescue StandardError => e
      $stderr.puts "[RENPY-MOVIE] sound not played: #{e.message}"
      false
    end

    # The cutscene plays while its pause lasts; at its last frame the pause
    # is given one more tick to end by itself (update_pause).
    def tick_cutscene
      rec = @cutscene
      if @pausing
        # loops: more passes after the first; below 0, for ever.
        return if advance_movie(rec, rec[:loops] < 0)
        if rec[:loops] > 0 && rewind_movie(rec)
          rec[:loops] -= 1
          return
        end
        @pause_left = 1
        @pause_hard = false
        return
      end
      close_movie(rec)
      RGSS::Audio.me_stop if rec[:sound]
      [rec[:spr], rec[:plate]].each do |s|
        s.bitmap.dispose
        s.dispose
      end
      @cutscene = nil
      $stderr.puts "[RENPY-MOVIE] #{rec[:file]}: cutscene over"
    end

    def drop_kids(spr)
      return if @atl_kids.nil?
      @atl_kids.dup.each do |rec|
        next unless rec[0].equal?(spr)
        rec[2].each { |k, _| k.dispose }
        @atl_kids.delete(rec)
        spr.visible = true
      end
    end

    # Frames are drawn once and kept, so a repeating animation only swaps
    # bitmaps; the first pass through it is logged.
    def swap_child(spr, src, label, n)
      @child_bmps ||= {}
      @child_specs ||= {}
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
        @child_specs[src] = spec
        $stderr.puts "[RENPY-ANIM] #{label} frame #{n}: #{src}"
      end
      spr.bitmap = bmp
      note_model(spr, @child_specs[src])
    rescue StandardError => e
      $stderr.puts "[RENPY] ATL #{label}: #{src.inspect} failed to load: #{e.message}"
    end

    # A built-in, an ATL name, a call of a parameterised one, a Transform
    # object, or several of them (pick_transform's list).
    def transform_known?(t)
      return true if Renpy::TRANSFORMS.key?(t) || @project.transforms.key?(Renpy.transform_call(t)[0])
      names = Renpy.transform_names(t)
      return names.all? { |n| transform_known?(n) } if names.size > 1
      !transform_object(t).nil?
    end

    # The properties of the Transform the expression t makes or names, nil
    # when it is none. As in Ren'Py, the image shown replaces its child.
    def transform_object(t)
      src = t.start_with?("Position(") ? "Transform#{t[8..]}" : t
      name = Renpy.transform_call(src)[0]
      return nil unless name == "Transform" || @store.key?(name)
      v = Renpy::Expr.value(src, @store)
      return nil unless v.is_a?(Renpy::PyNative) && v.kind == :disp && v.data[:type] == "Transform"
      v.data[:props]
    rescue Renpy::ExprError => e
      $stderr.puts "[RENPY] at #{t}: #{e.message}"
      nil
    end

    # The bound, expanded instructions for an `at` entry: `t(0.2, a=1)`'s
    # arguments evaluate in the store.
    def transform_instrs(t)
      name, args = Renpy.transform_call(t)
      unless @project.transforms.key?(name)
        return Renpy::ATL.object_instrs(transform_object(t) || {}, t)
      end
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
        next if sub.nil?
        at = sub[0] == :place ? sub[2] : {}
        parts.push([build_image(sub, w, h), at])
      end
      bw = 1
      bh = 1
      parts.each do |b, _|
        bw = b.width if b.width > bw
        bh = b.height if b.height > bh
      end
      # A Float position is a fraction of the largest layer; the image
      # grows to hold a layer placed past that.
      placed = parts.map do |b, at|
        x = at["xpos"] || 0
        y = at["ypos"] || 0
        [b, (x.is_a?(Float) ? x * bw : x).round + (at["xoffset"] || 0).round,
         (y.is_a?(Float) ? y * bh : y).round + (at["yoffset"] || 0).round]
      end
      placed.each do |b, x, y|
        bw = x + b.width if x + b.width > bw
        bh = y + b.height if y + b.height > bh
      end
      out = RGSS::Bitmap.new(bw, bh)
      placed.each do |b, x, y|
        out.blt(x, y, b, RGSS::Rect.new(0, 0, b.width, b.height))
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

    # ---- layer transforms ------------------------------------------------------

    # Layers a `show layer` / `camera` transform moves here: master (the
    # background and sprites) and screens (the drawn screens).
    LAYERS_DRAWN = %w[master screens].freeze
    LAYER_IDENTITY = [1.0, 0.0, 0.0, 0.0, 1.0].freeze

    # `show layer L at t` and `camera L at t` (kind :show_layer / :camera):
    # the layer drawn under the transforms, each an ATL player (layer_map).
    # frames fast-forwards one restored from a save or a rollback. With no
    # `at` and no block the kind's transforms are dropped.
    def show_layer(kind, text, atl_key, frames = 0)
      kind = kind.to_s
      what = kind == "camera" ? "camera" : "show layer"
      layer = text.split[0] || "master"
      unless LAYERS_DRAWN.include?(layer)
        $stderr.puts "[RENPY] #{what} #{layer}: only the master and screens layers are drawn here; not applied"
        return
      end
      players = []
      Renpy.show_at(text).each do |t|
        if transform_known?(t)
          players.push(layer_player(layer_instrs(t), "#{what} #{t}", frames))
        else
          $stderr.puts "[RENPY] #{what}: unknown transform #{t.inspect}; not applied"
        end
      end
      players.push(layer_player(transform_instrs(atl_key), "#{what} block", frames)) if @project.transforms.key?(atl_key)
      @layer_tf ||= {}
      tf = @layer_tf[layer] ||= {}
      if players.empty?
        $stderr.puts "[RENPY-LAYER] #{layer} #{what} cleared" unless tf.delete(kind).nil?
        return
      end
      tf[kind] = [players, text, atl_key]
      lens = players.map { |pl| pl.lens(@store) }.compact.first
      unless lens.nil?
        $stderr.puts "[RENPY-LAYER] #{layer} #{what}: perspective #{lens.map { |v| milli(v) }.join(' ')}"
        return
      end
      a, b, tx, ty, alpha = layer_map(layer)
      deg = Math.atan2(b, a) * 180.0 / Math::PI
      $stderr.puts "[RENPY-LAYER] #{layer} #{what}: origin #{tx.round},#{ty.round} zoom #{milli(Math.sqrt(a * a + b * b))} " \
                   "rotate #{milli(deg)} alpha #{milli(alpha)}"
      return unless layer == "screens"
      $stderr.puts "[RENPY-LAYER] screens: drawn screens follow; pointer hits and text windows stay untransformed"
    end

    def milli(v)
      r = (v * 1000).round
      r % 1000 == 0 ? (r / 1000).to_s : (r / 1000.0).to_s
    end

    def layer_instrs(t)
      return transform_instrs(t) unless Renpy::TRANSFORMS.key?(t)
      Renpy::ATL.expand([[:inherit, t]], @project.transforms)
    end

    def layer_player(instrs, label, frames)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      pl = Renpy::ATL.new(instrs, label, w, h, w, h, "topleft").advance(0.0)
      frames > 0 ? pl.advance(frames * Renpy::ATL::FRAME) : pl
    end

    # The layer transforms as save rows [kind, frames run, block key,
    # statement text]; saves and rollback snapshots share them. A finished
    # player stops counting, so the longest-running one has the frames.
    def layer_rows
      out = []
      (@layer_tf || {}).each_value do |tf|
        %w[show_layer camera].each do |k|
          e = tf[k]
          next if e.nil?
          t = e[0].map { |pl| pl.elapsed }.max
          out.push([k, (t / Renpy::ATL::FRAME).round.to_s, e[2].to_s, e[1]])
        end
      end
      out
    end

    # Puts back the rows' transforms, their ATL run on to where it was.
    def restore_layers(rows)
      unplace_layers
      @layer_tf = {}
      rows.each do |kind, frames, key, text|
        $stderr.puts "[RENPY-LAYER] restore #{kind} #{text} at frame #{frames}"
        show_layer(kind, text, key.empty? ? nil : key, frames.to_i)
      end
    end

    # scene drops the master layer's `show layer` transform
    # (config.scene_clears_layer_at_list); the camera stays.
    def scene_clears_layer
      tf = (@layer_tf || {})["master"]
      return if tf.nil? || tf.delete("show_layer").nil?
      $stderr.puts "[RENPY-LAYER] master: scene clears the show layer transform"
    end

    # The layer's map [a, b, tx, ty, alpha]: a layer point (x, y) lands at
    # (a*x - b*y + tx, b*x + a*y + ty). Ren'Py wraps the layer in its `show
    # layer` transforms, then the camera ones, each around the last: each
    # sees the box the one inside drew (ATL#extent) with the layer's centre
    # in its middle; position and anchor come per property from the
    # outermost transform that sets them, and the offsets add up.
    def layer_map(layer)
      w = RGSS::Graphics.width.to_f
      h = RGSS::Graphics.height.to_f
      cw = w
      ch = h
      a = 1.0
      b = 0.0
      alpha = 1.0
      pos = { "xpos" => 0.0, "ypos" => 0.0, "xanchor" => [:px, 0.0], "yanchor" => [:px, 0.0] }
      off = [0.0, 0.0]
      tf = (@layer_tf || {})[layer] || {}
      %w[show_layer camera].each do |k|
        next if tf[k].nil?
        tf[k][0].each do |pl|
          pd = pl.placed(cw, ch)
          %w[xpos ypos xanchor yanchor].each { |p| pos[p] = pd[p] unless pd[p].nil? }
          off = [off[0] + pd["xoffset"], off[1] + pd["yoffset"]]
          cw, ch = pl.extent(cw, ch)
          r = pl.angle * Math::PI / 180.0
          na = pl.zoom * Math.cos(r)
          nb = pl.zoom * Math.sin(r)
          a, b = [na * a - nb * b, na * b + nb * a]
          alpha *= pl.alpha
        end
      end
      cx = pos["xpos"] - Renpy::ATL.in_box(pos["xanchor"], cw) + cw / 2.0 + off[0]
      cy = pos["ypos"] - Renpy::ATL.in_box(pos["yanchor"], ch) + ch / 2.0 + off[1]
      [a, b, cx - (a * w / 2.0 - b * h / 2.0), cy - (b * w / 2.0 + a * h / 2.0), alpha]
    end

    # The sprites a layer draws: master's background and image tags, the
    # screens layer's drawn screens (called, shown, choice and overlays).
    def layer_sprites(layer)
      if layer == "master"
        sprites = [@bg] + @shown.values
        @hiding.each_value { |entry| sprites.push(entry[0]) } unless @hiding.nil?
        # A `contains` child drawn for a transition has its pictures ([3]).
        (@atl_kids || []).each { |rec| rec[2].each { |k, _| sprites.push(k) } if rec[3].nil? }
        return sprites
      end
      out = []
      ([@screen_call, @choice_view] + @screens_shown.values + (@overlays || []) + (@screens_leaving || [])).uniq.each do |v|
        out.concat(v.sprites) if v.is_a?(ScreenView)
      end
      out
    end

    # Steps the layer players a frame, then draws the layers through them
    # (undone by unplace_layers at the next frame's start, so every other
    # part of the scene keeps working in layer coordinates).
    def place_layers
      unless @layer_tf.nil?
        @layer_tf.each_value do |tf|
          tf.each_value { |e| e[0].each { |pl| pl.advance(Renpy::ATL::FRAME) unless pl.done? } }
        end
      end
      put_layers
    end

    def put_layers
      return unless @layer_saved.nil?
      staged = []
      lit = []
      blurred = []
      LAYERS_DRAWN.each do |layer|
        sp = layer_space(layer)
        next if sp.nil? && ((@layer_tf || {})[layer] || {}).empty?
        @layer_saved ||= []
        sprites = layer_sprites(layer)
        live = layer == "screens"
        look = layer_look(layer)
        unless look.nil?
          light_sprites(sprites, look, live)
          lit.concat(sprites)
          sp[:look] = look unless sp.nil?
          if look[:blur] > 0
            blurred.push(layer)
            # Seen through a lens the blur comes last; else the layer is
            # flat when it is blurred, and moved after that.
            whole = !sp.nil? && !sp[:lens].nil?
            staged.concat(sprites) unless sp.nil?
            place_sprites(sprites, whole ? sp : level_space(sp), layer, live) unless sp.nil?
            flat, live = blur_sprites(layer, sprites, look[:blur], live)
            next if whole
            sprites = [flat]
            sp = sp.reject { |k, _| k == :look } unless sp.nil?
          end
        end
        place_sprites(sprites, sp, layer, live)
        staged.concat(sprites) unless sp.nil?
      end
      drop_warped(staged)
      drop_lit(lit, blurred)
    end

    def place_sprites(sprites, sp, layer, live)
      if sp.nil?
        m = layer_map(layer)
        sprites.each { |spr| put_on_layer(spr, m) } unless m == LAYER_IDENTITY
      else
        drawn = sp[:solids].nil? ? sprites : sprites.each_with_index.sort_by { |spr, i| [sprite_num(spr.z, 0), i] }.map(&:first)
        drawn.each { |spr| stage_sprite(spr, sp, live) }
      end
    end

    # The stage of a layer before its own transforms.
    def level_space(sp)
      one = Renpy::Stage::IDENTITY
      sp.merge({ alpha: 1.0, m: one, world: one, eyes: one, proj: one, solids: sp[:solids].nil? ? nil : [] })
    end

    # The point of its picture a sprite turns and scales about: the one
    # `turn` set, else the middle.
    def sprite_pivot(spr)
      ox = sprite_num(spr.ox, 0)
      oy = sprite_num(spr.oy, 0)
      return [ox, oy] if ox != 0 || oy != 0 || spr.bitmap.nil?
      box = spr.src_rect
      [sprite_num(box.width, 0) / 2, sprite_num(box.height, 0) / 2]
    end

    # Assigning angle also pins the native pivot to (ox, oy).
    def pin_sprite(spr, ox, oy, angle)
      spr.ox = ox
      spr.oy = oy
      spr.angle = angle
    end

    # Everything drawing a sprite on its layer may change (unplace_layers
    # puts it back).
    def save_sprite(spr, px, py)
      b = spr.bitmap
      box = b.nil? ? nil : spr.src_rect
      @layer_saved.push([spr, { x: spr.x, y: spr.y, z: spr.z, zoom_x: sprite_num(spr.zoom_x, 1.0), zoom_y: sprite_num(spr.zoom_y, 1.0),
                                ox: sprite_num(spr.ox, 0), oy: sprite_num(spr.oy, 0), px: px, py: py,
                                angle: sprite_num(spr.angle, 0), opacity: sprite_num(spr.opacity, 255),
                                blend: sprite_num(spr.blend_type, 0),
                                mirror: spr.mirror ? true : false, visible: spr.visible ? true : false,
                                bitmap: b, box: box.nil? ? nil : [box.x, box.y, box.width, box.height] }])
    end

    def fade_sprite(spr, alpha)
      return if alpha == 1.0
      op = (sprite_num(spr.opacity, 255) * alpha).round
      spr.opacity = op < 0 ? 0 : (op > 255 ? 255 : op)
    end

    # The sprite turns and scales about its pivot, so that point is mapped
    # and the rest follows it.
    def put_on_layer(spr, m)
      a, b, tx, ty, alpha = m
      z = Math.sqrt(a * a + b * b)
      deg = Math.atan2(b, a) * 180.0 / Math::PI
      ox, oy = sprite_pivot(spr)
      save_sprite(spr, ox, oy)
      px = sprite_num(spr.x, 0) + ox
      py = sprite_num(spr.y, 0) + oy
      spr.x = (a * px - b * py + tx - ox).round
      spr.y = (b * px + a * py + ty - oy).round
      if z != 1.0 || deg != 0.0
        spr.zoom_x = sprite_num(spr.zoom_x, 1.0) * z
        spr.zoom_y = sprite_num(spr.zoom_y, 1.0) * z
        pin_sprite(spr, ox, oy, sprite_num(spr.angle, 0) - deg)
      end
      fade_sprite(spr, alpha)
    end

    # A screen redrawn meanwhile has a new sprite; the old one is gone.
    def unplace_layers
      saved = @layer_saved
      return if saved.nil?
      @layer_saved = nil
      live = layer_sprites("master") + layer_sprites("screens")
      (@blurred || {}).each_value do |r|
        spr = r[:spr]
        spr.visible = false
        next if saved.none? { |s, _| s.equal?(spr) }
        live.push(spr)
      end
      # One may be saved again once its layer's look is on it.
      saved.reverse_each do |spr, was|
        next unless live.any? { |s| s.equal?(spr) }
        unless was[:bitmap].equal?(spr.bitmap)
          spr.bitmap = was[:bitmap]
          x, y, w, h = was[:box]
          spr.src_rect = RGSS::Rect.new(x, y, w, h)
        end
        spr.mirror = was[:mirror] unless (spr.mirror ? true : false) == was[:mirror]
        spr.x = was[:x]
        spr.y = was[:y]
        spr.z = was[:z] unless spr.z == was[:z]
        unless spr.zoom_x == was[:zoom_x] && spr.zoom_y == was[:zoom_y] && spr.angle == was[:angle] && spr.ox == was[:ox] && spr.oy == was[:oy]
          spr.zoom_x = was[:zoom_x]
          spr.zoom_y = was[:zoom_y]
          pin_sprite(spr, was[:px], was[:py], was[:angle])
          spr.ox = was[:ox]
          spr.oy = was[:oy]
        end
        spr.opacity = was[:opacity]
        spr.blend_type = was[:blend] unless sprite_num(spr.blend_type, 0) == was[:blend]
        spr.visible = was[:visible]
      end
    end

    # The block's result, with the layers drawn transformed meanwhile.
    def layers_placed
      placed = @layer_saved.nil?
      put_layers if placed
      got = yield
      unplace_layers if placed
      got
    end

    def sprite_num(v, d)
      v.is_a?(Numeric) ? v : d
    end
  end
end
