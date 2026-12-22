# frozen_string_literal: true

module Selma
  class Sanitizer
    # A config resolved into tables the engine can index with a tag's index.
    #
    # The same rules are kept twice: `allowed` and `protocols` by name, for the general path, and as a matrix with a
    # row per element and a column per attribute. The column of a name of up to 12 lowercase letters and dashes is
    # looked up by its packed key, and the others in `long_names` come after those.
    class Policy # :nodoc:
      ALLOW = 1
      REMOVE_CONTENTS = 4
      WRAP_WHITESPACE = 8

      # What to do with an element, by tag index.
      KEEP = 0
      REMOVE = 1             # the tags go
      REMOVE_WITH_TEXT = 2   # and so does the content
      SPACE_BEFORE = 4
      SPACE_AFTER = 8

      # Attribute rules: 0 is not allowed, 1 allowed without a protocol list, PROTOCOLS + n allowed with list n.
      FORBIDDEN = 0
      ALLOWED = 1
      PROTOCOLS = 2

      PACKED_NAME_LIMIT = 12
      HREF = 0

      # Which protocols an attribute accepts, compared as they are given in the config.
      Protocols = Struct.new(:any, :slash, :hash, :names)

      attr_reader :flags, :actions, :allow_comments, :allow_doctype, :escape_tagfilter,
        :allowed, :protocols, :everywhere,
        :keys, :key_ids, :key_mask, :rules, :rows, :custom_rows, :row_size, :protocol_lists,
        :long_names, :first_long_id

      class << self
        def action(flags, tag)
          return KEEP if flags & ALLOW != 0

          known = Tags::FLAGS[tag]
          return REMOVE | REMOVE_WITH_TEXT if known & Tags::REMOVE_TEXT != 0 || flags & REMOVE_CONTENTS != 0
          return REMOVE if flags & WRAP_WHITESPACE == 0

          known & Tags::SELF_CLOSING == 0 ? REMOVE | SPACE_BEFORE | SPACE_AFTER : REMOVE | SPACE_AFTER
        end
      end

      # What to do with an element the config does not mention.
      ACTIONS = Array.new(Tags::NAMES.size + 1) { |tag| action(0, tag) }.freeze

      def initialize(config)
        # like the native gem, without default values and whatever a subclass of Hash does
        config = Hash[config]
        @flags = Array.new(Tags::NAMES.size + 1, 0)
        read_elements(config)
        @everywhere = {}
        @allowed = {}
        @protocols = {}
        read_attributes(Hash[config[:attributes]]) if config[:attributes].is_a?(Hash)
        read_protocols(Hash[config[:protocols]]) if config[:protocols].is_a?(Hash)
        @escape_tagfilter = config.fetch(:escape_tagfilter, true) ? true : false
        @allow_comments = config.fetch(:allow_comments, false) ? true : false
        @allow_doctype = config.fetch(:allow_doctype, true) ? true : false
        @actions = ACTIONS.dup
        @flags.each_with_index { |flags, tag| @actions[tag] = self.class.action(flags, tag) if flags > 0 }
        pack_rules
      end

      def disallowed?(tag)
        @flags[tag] & ALLOW == 0
      end

      private

      def read_elements(config)
        flag_all(config[:elements], ALLOW)
        if config.key?(:remove_contents)
          case (remove = config[:remove_contents])
          when true then @flags.map! { |flags| flags | REMOVE_CONTENTS }
          # Selma clears every flag but this one here, so `false` disallows all elements
          when false then @flags.map! { |flags| flags & REMOVE_CONTENTS }
          when Array then flag_all(remove, REMOVE_CONTENTS)
          else raise ArgumentError, "remove_contents must be `true`, `false`, or an array"
          end
        end
        flag_all(config[:whitespace_elements], WRAP_WHITESPACE)
      end

      # Names are matched as written: anything Selma does not know, including `B`, stands for all unknown elements.
      def flag_all(names, flag)
        return unless names.is_a?(Array)

        names.each { |name| @flags[Tags.index(Coercion.utf8(name))] |= flag if name.is_a?(String) }
      end

      # What the engine looks a name up by, which is binary. ASCII is the same in either encoding.
      def key(name)
        name = Coercion.utf8(name)
        name.ascii_only? ? name : name.b
      end

      def read_attributes(attributes)
        attributes.each do |element, names|
          given = nil
          Coercion.array(names).each do |name|
            next unless name.is_a?(String)

            given ||= allowed_for(key(element.to_s))
            given[key(name)] = true
          end
        end
      end

      def allowed_for(element)
        element == "all" ? @everywhere : @allowed[element] ||= {}
      end

      def read_protocols(protocols)
        protocols.each do |element, attributes|
          element = key(element)
          Hash[Coercion.hash(attributes)].each do |attribute, list|
            attribute = key(attribute)
            if list.is_a?(Array)
              raise ArgumentError, "`:all` must be passed outside of an array" if list.include?(:all)
            elsif list == :all
              list = ["all"]
            else
              raise ArgumentError, "Protocol list must be an array, or just `:all`"
            end
            names = list.flat_map { |name| protocol_names(name) }
            next if names.empty?

            # the same name may be there twice, in different encodings
            given = @protocols[element] ||= {}
            given[attribute] = given.key?(attribute) ? given[attribute] + names : names
          end
        end
        @protocols.each_value { |given| given.transform_values! { |names| protocol_list(names) } }
      end

      def protocol_list(names)
        # a value is lowercased before the comparison, so other names never match
        Protocols.new(names.include?("all"), names.include?("/"), names.include?("#"), names.grep_v(/[A-Z]/).freeze)
      end

      def protocol_names(name)
        case name
        when String
          name = name.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) unless name.encoding == Encoding::UTF_8
          [name.ascii_only? ? name : name.b]
        when :relative then ["#", "/"]
        else []
        end
      end

      # ---- packed attribute rules ------------------------------------------------------------------------------------

      def pack_rules
        names = ["href"] | @everywhere.keys | @allowed.each_value.flat_map(&:keys)
        packable, others = names.partition { |name| name.match?(/\A[a-z-]{1,12}\z/) }
        build_keys(packable)
        # a name with an uppercase letter is never found, because attribute names are lowercased first
        @long_names = others.grep_v(/[A-Z]/)
        @first_long_id = packable.size
        ids = (packable + @long_names).each_with_index.to_h
        @row_size = ids.size
        @protocol_lists = []
        @rows = Array.new(Tags::NAMES.size + 1, 0)
        @custom_rows = {}
        everywhere = Array.new(@row_size, FORBIDDEN)
        ids.each { |name, id| everywhere[id] = ALLOWED if @everywhere.key?(name) }
        @rules = everywhere.dup
        (@allowed.keys | @protocols.keys).each do |element|
          offset = @rules.size
          @rules.concat(row(element, ids, everywhere))
          tag = Tags.index(element)
          tag == Tags::UNKNOWN ? @custom_rows[Tags.key(element)] = offset : @rows[tag] = offset
        end
      end

      def row(element, ids, everywhere)
        row = everywhere.dup
        @allowed[element]&.each_key do |name|
          id = ids[name]
          row[id] = ALLOWED if id
        end
        @protocols[element]&.each do |name, list|
          id = ids[name]
          next if id.nil? || row[id] == FORBIDDEN

          row[id] = PROTOCOLS + @protocol_lists.size
          @protocol_lists << list
        end
        row
      end

      def build_keys(names)
        size = 64
        size *= 2 while size < names.size * 4
        @key_mask = size - 1
        @keys = Array.new(size, 0)
        @key_ids = Array.new(size, 0)
        names.each_with_index do |name, id|
          key = 0
          index = 0
          while index < name.bytesize
            byte = name.getbyte(index)
            key = (key * 32) + (byte == 45 ? 27 : byte - 96)
            index += 1
          end
          slot = (key ^ (key >> 7) ^ (key >> 17)) & @key_mask
          slot = (slot + 1) & @key_mask while @keys[slot] != 0
          @keys[slot] = key
          @key_ids[slot] = id
        end
      end
    end

    private_constant :Policy
  end
end
