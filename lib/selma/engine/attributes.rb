# frozen_string_literal: true

module Selma
  class Engine
    # Scans tag names and attributes into integers.

    DOUBLE_QUOTE = "\"".b.freeze
    SINGLE_QUOTE = "'".b.freeze

    # Attribute names of up to this many letters and dashes are packed into one Fixnum.
    PACKED_ATTRIBUTE_LIMIT = 12

    private

    def setup_attributes
      @name_end = 0
      @name_key = 0
      @self_closing = false
      @ends_in_equals = false
      # The attribute scanned last. A name or value is a pair of offsets; an attribute without a value has -1 for both
      # ends of it.
      @scanned_key = 0
      @scanned_name_to = 0
      @scanned_value_from = 0
      @scanned_value_to = 0
      @scanned_to = 0
      @scanned_plain = false # whether the value is known to have no `&`, `<`, `>` and `"`
      # The same for all attributes of the current tag where that is needed, as parallel arrays that are reused.
      @attribute_count = 0
      @name_from = []
      @name_to = []
      @value_from = []
      @value_to = []
      @raw_to = []
    end

    def reset_attributes
      @attribute_count = 0
    end

    # Scans the tag name that starts at *pos* with a letter. Returns its index and leaves the end of the name in
    # @name_end, which is -1 when the input ends inside the name. The packed name of an UNKNOWN tag is in @name_key, or 0
    # when it cannot be packed.
    def scan_tag_name(pos)
      src = @src
      len = src.bytesize
      from = pos
      limit = pos + Tags::PACKED_NAME_LIMIT
      limit = len if limit > len
      key = 0
      while pos < limit
        byte = src.getbyte(pos)
        letter = byte | 32 # in lowercase, and no other character becomes a letter this way
        if letter >= 97 && letter <= 122
          key = (key * 32) + letter - 91
        elsif byte == 62 || byte == 32
          @name_end = pos
          # `tag_index`, which is too long for ZJIT to inline
          entry = Tags::ENTRIES[(key ^ (key >> 9) ^ (key >> 16) ^ (key >> 27)) & Tags::SLOT_MASK]
          return entry & 255 if entry >> 8 == key

          @name_key = key
          return Tags::UNKNOWN
        elsif byte >= 49 && byte <= 54
          key = (key * 32) + byte - 49
        else
          break
        end
        pos += 1
      end
      scan_long_tag_name(from, pos, key)
    end

    def tag_index(key)
      entry = Tags::ENTRIES[(key ^ (key >> 9) ^ (key >> 16) ^ (key >> 27)) & Tags::SLOT_MASK]
      entry >> 8 == key ? entry & 255 : Tags::UNKNOWN
    end

    # The rest of a name that did not end within the packed part.
    def scan_long_tag_name(from, pos, key)
      src = @src
      len = @len
      packed_to = pos
      @name_key = 0
      while pos < len
        byte = src.getbyte(pos)
        if byte == 62 || byte == 47 || whitespace?(byte)
          @name_end = pos
          if pos == packed_to
            @name_key = key
            return tag_index(key)
          end
          return Tags::FOREIGNOBJECT if same_name?(from, pos, Tags::NAMES[Tags::FOREIGNOBJECT])

          return Tags::UNKNOWN
        end
        pos += 1
      end
      @name_end = -1
      Tags::UNKNOWN
    end

    # The lowercased name between two offsets, for elements outside the tag table.
    def name_string(from, to)
      name = @src.byteslice(from, to - from)
      name.downcase!
      name
    end

    # Scans from the end of the tag name to the end of the tag. Returns the offset after its `>`, or -1 when the input
    # ends first. The attributes are only recorded on demand.
    def scan_attributes(pos, record)
      count = 0
      @self_closing = false
      @ends_in_equals = false
      while (from = next_attribute(pos)) >= 0
        if @src.getbyte(from) == 62
          @attribute_count = count
          return from + 1
        end
        pos = scan_after_name(attribute_name_end(from + 1))
        break if pos < 0

        record_attribute(count, from) if record
        count += 1
      end
      @attribute_count = count
      -1
    end

    def record_attribute(index, from)
      @name_from[index] = from
      @name_to[index] = @scanned_name_to
      @value_from[index] = @scanned_value_from
      @value_to[index] = @scanned_value_to
      @raw_to[index] = @scanned_to
    end

    # The offset of the first character of the next attribute, or of the `>` that ends the tag, or -1.
    def next_attribute(pos)
      src = @src
      len = src.bytesize
      while pos < len
        byte = src.getbyte(pos)
        return pos if byte >= 62

        if byte == 32
          pos += 1
        elsif byte == 47
          pos += 1
          if pos < len && src.getbyte(pos) == 62
            @self_closing = true
            return pos
          end
        elsif whitespace?(byte)
          pos += 1
        else
          return pos
        end
      end
      -1
    end

    # Scans the rest of an attribute whose name ends at *pos*. Returns the offset after it, or -1 when the input ends
    # inside it.
    def scan_after_name(pos)
      src = @src
      len = src.bytesize
      return -1 if pos >= len

      @scanned_name_to = pos
      @scanned_to = pos
      return scan_value(pos + 1) if src.getbyte(pos) == 61

      pos = skip_whitespace(pos)
      return -1 if pos >= len
      return scan_value(pos + 1) if src.getbyte(pos) == 61

      @scanned_value_from = -1
      @scanned_value_to = -1
      pos
    end

    # Scans an attribute name and leaves its key in @scanned_key, which is 0 for one that cannot be packed. Returns the
    # offset after it.
    def scan_attribute_name(pos)
      src = @src
      len = src.bytesize
      from = pos
      limit = pos + PACKED_ATTRIBUTE_LIMIT
      limit = len if limit > len
      key = 0
      while pos < limit
        byte = src.getbyte(pos)
        letter = byte | 32
        if letter >= 97 && letter <= 122
          key = (key * 32) + letter - 96
        elsif byte == 61
          break
        elsif byte == 45
          key = (key * 32) + 27
        else
          break
        end
        pos += 1
      end
      # the first character belongs to the name whatever it is
      if pos == from
        pos += 1
        key = 0
      end
      packed_to = pos
      pos = attribute_name_end(pos) unless pos < len && src.getbyte(pos) == 61
      @scanned_key = pos == packed_to ? key : 0
      pos
    end

    def attribute_name_end(pos)
      src = @src
      len = src.bytesize
      while pos < len
        byte = src.getbyte(pos)
        break if byte <= 62 && (byte >= 61 || byte == 32 || byte == 47 || whitespace?(byte))

        pos += 1
      end
      pos
    end

    # *pos* is after the equals sign.
    def scan_value(pos)
      src = @src
      len = src.bytesize
      return -1 if pos >= len

      byte = src.getbyte(pos)
      if byte <= 32 && whitespace?(byte)
        pos = skip_whitespace(pos)
        return -1 if pos >= len

        byte = src.getbyte(pos)
      end
      if byte == 34 || byte == 39
        from = pos + 1
        to = src.byteindex(byte == 34 ? DOUBLE_QUOTE : SINGLE_QUOTE, from)
        return -1 unless to

        @scanned_plain = false
        pos = to + 1
        @scanned_to = pos
      elsif byte == 62
        @ends_in_equals = true
        from = to = -1
      else
        from = pos
        pos = to = unquoted_value_end(pos)
        return -1 if pos >= len

        @scanned_to = pos
      end
      @scanned_value_from = from
      @scanned_value_to = to
      pos
    end

    def unquoted_value_end(pos)
      src = @src
      len = src.bytesize
      plain = true
      while pos < len
        byte = src.getbyte(pos)
        if byte <= 62
          break if byte == 62 || whitespace?(byte)

          plain = false if byte == 38 || byte == 60 || byte == 34
        end
        pos += 1
      end
      @scanned_plain = plain
      pos
    end
  end
end
