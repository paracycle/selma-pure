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
      @self_closing = false
      @ends_in_equals = false
      # The attribute scanned last. A name or value is a pair of offsets; an attribute without a value has -1 for both
      # ends of it.
      @scanned_key = 0
      @scanned_name_to = 0
      @scanned_value_from = 0
      @scanned_value_to = 0
      @scanned_to = 0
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
    # @name_end, which is -1 when the input ends inside the name.
    def scan_tag_name(pos)
      src = @src
      from = pos
      limit = pos + Tags::PACKED_NAME_LIMIT
      limit = @len if limit > @len
      key = 0
      while pos < limit
        byte = src.getbyte(pos)
        if byte >= 97 && byte <= 122
          key = (key * 32) + byte - 91
        elsif byte == 62 || byte == 32 || byte == 47 || byte == 10 || byte == 9 || byte == 13 || byte == 12
          @name_end = pos
          return tag_index(key)
        elsif byte >= 65 && byte <= 90
          key = (key * 32) + byte - 59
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
      keys = Tags::KEYS
      slot = (key ^ (key >> 11) ^ (key >> 23)) & Tags::SLOT_MASK
      while (found = keys[slot]) != key
        return Tags::UNKNOWN if found == 0

        slot = (slot + 1) & Tags::SLOT_MASK
      end
      Tags::IDS[slot]
    end

    # The rest of a name that did not end within the packed part.
    def scan_long_tag_name(from, pos, key)
      src = @src
      len = @len
      packed_to = pos
      while pos < len
        byte = src.getbyte(pos)
        if byte == 62 || byte == 47 || whitespace?(byte)
          @name_end = pos
          return tag_index(key) if pos == packed_to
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
        pos = scan_attribute(from)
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
        if byte == 47
          pos += 1
          if pos < len && src.getbyte(pos) == 62
            @self_closing = true
            return pos
          end
        elsif byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)
          pos += 1
        else
          return pos
        end
      end
      -1
    end

    # Scans one attribute. Returns the offset after it, or -1 when the input ends inside it.
    def scan_attribute(pos)
      src = @src
      len = src.bytesize
      pos = scan_attribute_name(pos)
      return -1 if pos >= len

      @scanned_name_to = pos
      @scanned_to = pos
      byte = src.getbyte(pos)
      if byte != 61
        if byte != 62 && byte != 47
          pos = skip_whitespace(pos)
          return -1 if pos >= len

          byte = src.getbyte(pos)
        end
        if byte != 61
          @scanned_value_from = -1
          @scanned_value_to = -1
          return pos
        end
      end
      scan_value(pos + 1)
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
        if byte >= 97 && byte <= 122
          key = (key * 32) + byte - 96
        elsif byte == 61
          break
        elsif byte == 45
          key = (key * 32) + 27
        elsif byte >= 65 && byte <= 90
          key = (key * 32) + byte - 64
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
      if pos < len && src.getbyte(pos) != 61
        packed_to = pos
        pos = attribute_name_end(pos)
        key = 0 if pos != packed_to
      end
      @scanned_key = key
      pos
    end

    def attribute_name_end(pos)
      src = @src
      len = src.bytesize
      while pos < len
        byte = src.getbyte(pos)
        break if byte == 61 || byte == 62 || byte == 32 || byte == 47 || (byte <= 13 && byte >= 9 && byte != 11)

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
      if byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)
        pos = skip_whitespace(pos)
        return -1 if pos >= len

        byte = src.getbyte(pos)
      end
      if byte == 34 || byte == 39
        from = pos + 1
        to = src.byteindex(byte == 34 ? DOUBLE_QUOTE : SINGLE_QUOTE, from)
        return -1 unless to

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
      while pos < len
        byte = src.getbyte(pos)
        break if byte == 62 || byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)

        pos += 1
      end
      pos
    end
  end
end
