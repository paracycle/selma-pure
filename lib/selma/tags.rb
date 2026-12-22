# frozen_string_literal: true

module Selma
  # What the engine knows about tag names. A name is identified by its index in Selma's own tag list; every
  # name outside that list is UNKNOWN and is compared as a string.
  module Tags # :nodoc:
    NAMES = %w[
      html head title base link meta style script noscript template body article section nav aside h1 h2 h3 h4 h5 h6
      hgroup header footer address p hr pre blockquote ol ul li dl dt dd figure figcaption main div a em strong small s
      cite q dfn abbr data time code var samp kbd sub sup i b u mark ruby rt rp bdi bdo span br wbr ins del image img
      iframe embed object param video audio source track canvas map area math mi mo mn ms mtext mglyph malignmark
      annotation svg foreignobject desc table caption colgroup col tbody thead tfoot tr td th form fieldset legend label
      input button select datalist optgroup option textarea keygen output progress meter details summary menu menuitem
      applet acronym bgsound dir frame frameset noframes listing xmp nextid noembed plaintext rb strike basefont big
      blink center font marquee multicol nobr spacer tt rtc dialog
    ].map!(&:freeze).freeze

    UNKNOWN = NAMES.size
    INDEX = NAMES.each_with_index.to_h.freeze

    # A name of up to 12 letters and the digits 1 to 6 packs into one Fixnum, five bits per character: digits are 0..5
    # and letters 6..31. Names start with a letter, so two names have the same key only when they are the same name.
    PACKED_NAME_LIMIT = 12
    FOREIGNOBJECT = INDEX.fetch("foreignobject")

    # The table that finds a tag's index by its packed name: an entry is the name * 256 + the index. The shifts in `slot`
    # are chosen so that every name has a slot of its own, which leaves one comparison for a lookup.
    SLOT_MASK = 2047

    class << self
      def pack(name)
        name.each_byte.inject(0) { |key, byte| (key * 32) + (byte >= 97 ? byte - 91 : byte - 49) }
      end

      def unpack(key)
        name = +""
        while key > 0
          name << (key % 32 >= 6 ? (key % 32) + 91 : (key % 32) + 49)
          key /= 32
        end
        name.reverse
      end

      def slot(key)
        (key ^ (key >> 9) ^ (key >> 16) ^ (key >> 27)) & SLOT_MASK
      end

      # The index of an already lowercased name.
      def index(name)
        INDEX.fetch(name, UNKNOWN)
      end

      # What the engine looks up a name outside this list by: packed if possible.
      def key(name)
        name.match?(/\A[a-z][a-z1-6]{0,11}\z/) ? pack(name) : name
      end

      private

      def bits(flag, names)
        names.split.each { |name| FLAG_BUILDER[INDEX.fetch(name)] |= flag }
      end
    end

    entries = Array.new(SLOT_MASK + 1, UNKNOWN)
    NAMES.each do |name|
      next if name.size > PACKED_NAME_LIMIT

      key = pack(name)
      raise "two tag names share a slot" if entries[slot(key)] != UNKNOWN

      entries[slot(key)] = (key * 256) + INDEX.fetch(name)
    end
    ENTRIES = entries.freeze

    # Text parsing modes; TEXT_BITS of a tag's flags hold the mode its start tag switches to.
    DATA = 0
    RCDATA = 1
    RAWTEXT = 2
    SCRIPT = 3
    PLAINTEXT = 4
    CDATA = 5
    # Data tokenization with another text type, see Engine#leave_start_tag.
    DATA_AS_OTHER = 6
    TEXT_BITS = 7

    VOID = 8             # has no end tag in HTML
    SELF_CLOSING = 16    # Selma's own list, a superset of VOID
    REMOVE_TEXT = 32     # content goes too when Selma removes the element
    ESCAPEWORTHY = 64    # looked for again in the final pass
    WATCHED = 128        # the start tag changes how what follows is parsed, even in plain HTML
    LEAVES_FOREIGN = 256 # a start tag that ends svg and math content
    NOT_ANCESTOR = 512   # never an ancestor inside an integration point
    GUARDED = 1024       # switches to a text mode, so its place must not be ambiguous

    FLAG_BUILDER = Array.new(NAMES.size + 1, 0)
    private_constant :FLAG_BUILDER
    bits(RCDATA, "textarea title")
    bits(PLAINTEXT, "plaintext")
    bits(SCRIPT, "script")
    bits(RAWTEXT, "style iframe xmp noembed noframes noscript")
    bits(VOID, "area base basefont bgsound br col embed hr img input keygen link meta param source track wbr")
    bits(SELF_CLOSING, "base link meta hr br wbr img embed param source track area col input keygen menuitem bgsound " \
      "frame basefont")
    bits(REMOVE_TEXT, "script style math svg iframe noembed noframes noscript plaintext xmp")
    bits(ESCAPEWORTHY, "title textarea style xmp iframe noembed noframes script plaintext")
    bits(GUARDED, "textarea title plaintext script style iframe xmp noembed noframes noscript")
    bits(WATCHED, "textarea title plaintext script style iframe xmp noembed noframes noscript svg math select frameset")
    bits(LEAVES_FOREIGN, "b big blockquote body br center code dd div dl dt em embed h1 h2 h3 h4 h5 h6 head hr i img " \
      "li listing menu meta nobr ol p pre ruby s small span strong strike sub sup table tt u ul var")
    bits(NOT_ANCESTOR, "area base basefont bgsound br col embed hr img input keygen link meta param source track wbr " \
      "head body html")
    FLAGS = FLAG_BUILDER.freeze

    HTML = INDEX.fetch("html")
    BR = INDEX.fetch("br")
    P = INDEX.fetch("p")
    SVG = INDEX.fetch("svg")
    MATH = INDEX.fetch("math")
    FONT = INDEX.fetch("font")
    META = INDEX.fetch("meta")
    IFRAME = INDEX.fetch("iframe")
    SELECT = INDEX.fetch("select")
    FRAMESET = INDEX.fetch("frameset")
    TEMPLATE = INDEX.fetch("template")
    TEXTAREA = INDEX.fetch("textarea")
    INPUT = INDEX.fetch("input")
    KEYGEN = INDEX.fetch("keygen")
    SCRIPT_TAG = INDEX.fetch("script")
    NOFRAMES = INDEX.fetch("noframes")
    NOSCRIPT = INDEX.fetch("noscript")
    TITLE = INDEX.fetch("title")
    DESC = INDEX.fetch("desc")
    MI = INDEX.fetch("mi")
    MO = INDEX.fetch("mo")
    MN = INDEX.fetch("mn")
    MS = INDEX.fetch("ms")
    MTEXT = INDEX.fetch("mtext")

    # The names below only matter inside an integration point, where elements are tracked by name.
    SPECIAL = %w[
      area base basefont bgsound blockquote body br center col dd div dl dt embed frameset h1 h2 h3 h4 h5 h6 head hr
      iframe img input keygen li link listing menu meta noembed noframes noscript ol p param plaintext pre script select
      source style table template textarea title track ul wbr xmp address applet article aside button caption colgroup
      details dir fieldset figcaption figure footer form frame header hgroup html main marquee nav object search section
      summary tbody td tfoot th thead tr
    ].to_h { |name| [name, true] }.freeze

    SCOPE_BOUNDARY = %w[table template applet caption td th marquee object].to_h { |name| [name, true] }.freeze

    CLOSES_SPECIAL = %w[
      blockquote center dd div dl dt h1 h2 h3 h4 h5 h6 li listing menu ol p pre ul address article aside button details
      dialog dir fieldset figcaption figure footer header hgroup main nav search section summary
    ].to_h { |name| [name, true] }.freeze
  end

  private_constant :Tags
end
