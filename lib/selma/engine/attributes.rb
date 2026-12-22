# frozen_string_literal: true

module Selma
  class Engine
    # Scans tag names and attributes into integers.

    DOUBLE_QUOTE = "\"".b.freeze
    SINGLE_QUOTE = "'".b.freeze

    # Attribute names of up to this many letters and dashes are packed into one Fixnum.
    PACKED_ATTRIBUTE_LIMIT = 12

    private

    # The attributes of the current tag, as parallel arrays that are reused for every tag. A name or value is a pair
    # of offsets; an attribute without a value has -1 for both ends of it.
    def setup_attributes
      @name_end = 0
      @attribute_count = 0
      @self_closing = false
      @ends_in_equals = false
      @attribute_key = []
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
    # ends first.
    def scan_attributes(pos)
      src = @src
      len = @len
      count = 0
      @self_closing = false
      @ends_in_equals = false
      while pos < len
        byte = src.getbyte(pos)
        if byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)
          pos += 1
        elsif byte == 62
          @attribute_count = count
          return pos + 1
        elsif byte == 47
          pos += 1
          if pos < len && src.getbyte(pos) == 62
            @self_closing = true
            @attribute_count = count
            return pos + 1
          end
        else
          pos = scan_attribute(pos, count)
          if pos < 0
            @attribute_count = count
            return pos
          end

          count += 1
        end
      end
      @attribute_count = count
      -1
    end

    # Scans one attribute. Returns the offset after it, or -1 when the input ends inside it.
    def scan_attribute(pos, index)
      src = @src
      len = @len
      from = pos
      limit = pos + PACKED_ATTRIBUTE_LIMIT
      limit = len if limit > len
      key = 0
      byte = 0
      while pos < limit
        byte = src.getbyte(pos)
        if byte >= 97 && byte <= 122
          key = (key * 32) + byte - 96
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
      while true
        return -1 if pos >= len

        byte = src.getbyte(pos)
        break if byte == 61 || byte == 62 || byte == 47 || byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)

        key = 0
        pos += 1
      end
      @attribute_key[index] = key
      @name_from[index] = from
      @name_to[index] = pos
      if byte != 61
        pos = skip_whitespace(pos) if byte != 62 && byte != 47
        return -1 if pos >= len

        if src.getbyte(pos) != 61
          @value_from[index] = -1
          @value_to[index] = -1
          @raw_to[index] = @name_to[index]
          return pos
        end
      end
      scan_value(pos + 1, index)
    end

    def scan_value(pos, index)
      src = @src
      len = @len
      return -1 if pos >= len

      byte = src.getbyte(pos)
      if byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)
        pos = skip_whitespace(pos)
        return -1 if pos >= len

        byte = src.getbyte(pos)
      end
      if byte == 34 || byte == 39
        pos += 1
        close = src.byteindex(byte == 34 ? DOUBLE_QUOTE : SINGLE_QUOTE, pos)
        return -1 unless close

        @value_from[index] = pos
        @value_to[index] = close
        @raw_to[index] = close + 1
        close + 1
      elsif byte == 62
        @ends_in_equals = true
        @value_from[index] = -1
        @value_to[index] = -1
        @raw_to[index] = @name_to[index]
        pos
      else
        @value_from[index] = pos
        while pos < len
          byte = src.getbyte(pos)
          break if byte == 62 || byte == 32 || (byte <= 13 && byte >= 9 && byte != 11)

          pos += 1
        end
        return -1 if pos >= len

        @value_to[index] = pos
        @raw_to[index] = pos
        pos
      end
    end
  end
end
