# frozen_string_literal: true

module Selma
  class Engine
    # Matches the current start tag against the selectors of all handlers.

    private

    def setup_matching(matcher)
      @matcher = matcher
      @certain = matcher.certain
      @possible = matcher.possible
      # whether what matches depends on other elements
      @matches_in_context = matcher.combines || matcher.counts_children || matcher.counts_types
      @counts_children = matcher.counts_children
      @counts_types = matcher.counts_types
      # per number of open elements
      @try_on_children = [0]
      @try_on_descendants = [0]
      @child_count = [0]
      @type_counts = [{}]
      @type_count = 0
      # what the current tag matched
      @matched_elements = 0
      @matched_text = 0
      @matched_children = 0
      @matched_descendants = 0
    end

    def reset_matching
      @child_count[0] = 0
      @type_counts[0].clear if @counts_types
    end

    def match(tag, namespace, name_from)
      @matched_elements = 0
      @matched_text = 0
      certain = @certain[tag]
      possible = @possible[tag]
      if @matches_in_context
        depth = @depth
        count_child(tag, depth, name_from) if @counts_children || @counts_types
        candidates = @matcher.roots | @try_on_children[depth] | @try_on_descendants[depth]
        certain &= candidates
        possible &= candidates
        @matched_children = 0
        @matched_descendants = 0
      end
      node = 0
      while certain > 0
        accept(node) if certain & 1 == 1
        certain >>= 1
        node += 1
      end
      node = 0
      while possible > 0
        accept(node) if possible & 1 == 1 && node_matches?(node, tag, namespace, name_from)
        possible >>= 1
        node += 1
      end
    end

    def accept(node)
      matcher = @matcher
      @matched_elements |= matcher.element_bits[node]
      @matched_text |= matcher.text_bits[node]
      return unless @matches_in_context

      @matched_children |= matcher.child_nodes[node]
      @matched_descendants |= matcher.descendant_nodes[node]
    end

    def count_child(tag, depth, name_from)
      @child_count[depth] += 1
      return unless @counts_types

      type = tag == Tags::UNKNOWN ? name_string(name_from, @name_end) : tag
      counts = @type_counts[depth]
      counts[type] = counts.fetch(type, 0) + 1
      @type_count = counts[type]
    end

    # Prepares matching for the content of an element opened at *depth*.
    def open_matching(depth)
      @try_on_children[depth + 1] = @matched_children
      @try_on_descendants[depth + 1] = @try_on_descendants[depth] | @matched_descendants
      @child_count[depth + 1] = 0
      return unless @counts_types

      @type_counts[depth + 1] ? @type_counts[depth + 1].clear : @type_counts[depth + 1] = {}
    end

    # Whether lol-html needs the attributes of a tag before it can tell what matches.
    def wants_attributes?(tag, name_from)
      nodes = @possible[tag]
      if @matches_in_context
        depth = @depth
        count_child(tag, depth, name_from) if @counts_children || @counts_types
        nodes &= @matcher.roots | @try_on_children[depth] | @try_on_descendants[depth]
      end
      @matcher.attribute_tests.each_with_index.any? do |tests, node|
        nodes & (1 << node) != 0 && !tests.empty? && tag_matches?(node, tag, name_from)
      end
    end

    def node_matches?(node, tag, namespace, name_from)
      return false unless tag_matches?(node, tag, name_from)

      tests = @matcher.attribute_tests[node]
      index = 0
      while index < tests.size
        test = tests[index]
        return false if attribute_holds?(test, namespace) == test[0]

        index += 1
      end
      true
    end

    def tag_matches?(node, tag, name_from)
      tests = @matcher.tag_tests[node]
      index = 0
      while index < tests.size
        test = tests[index]
        return false if tag_test_holds?(test, tag, name_from) == test[0]

        index += 1
      end
      true
    end

    def tag_test_holds?(test, tag, name_from)
      case test[1]
      when :name then tag == test[3] && (tag != Tags::UNKNOWN || same_name?(name_from, @name_end, test[2]))
      when :nth_child then nth?(@child_count[@depth], test[2], test[3])
      when :nth_of_type then nth?(@type_count, test[2], test[3])
      when :any then true
      else false
      end
    end

    # Whether *index* is step * n + offset for some n >= 0, in 32-bit arithmetic.
    def nth?(index, step, offset)
      distance = index - offset
      distance -= 2**32 if distance > 2**31 - 1
      return distance == 0 if step == 0
      return false if (distance < 0 && step > 0) || (distance > 0 && step < 0)

      distance % step == 0
    end

    # Selectors see attribute values as they are in the source.
    def attribute_holds?(test, namespace)
      kind = test[1]
      case kind
      when :id then (index = source_attribute("id")) >= 0 && bytes_at?(@value_from[index], @value_to[index], test[2], false)
      when :class then (index = source_attribute("class")) >= 0 && word_at?(index, test[2], false)
      when :exists then source_attribute(test[2]) >= 0
      else
        expected = test[3]
        return false if expected.empty? && kind != :equal && kind != :dash

        index = source_attribute(test[2])
        return false if index < 0

        fold = test[4] == :insensitive || (test[4] == :html && namespace == NS_HTML)
        value_holds?(kind, index, expected, fold)
      end
    end

    def value_holds?(kind, index, expected, fold)
      from = @value_from[index]
      to = @value_to[index]
      size = expected.bytesize
      case kind
      when :equal then bytes_at?(from, to, expected, fold)
      when :includes then word_at?(index, expected, fold)
      when :prefix then to - from >= size && bytes_at?(from, from + size, expected, fold)
      when :suffix then to - from >= size && bytes_at?(to - size, to, expected, fold)
      when :dash
        bytes_at?(from, to, expected, fold) ||
          (to - from > size && @src.getbyte(from + size) == 45 && bytes_at?(from, from + size, expected, fold))
      else
        return false if from < 0

        value = @src.byteslice(from, to - from)
        fold ? value.downcase.include?(expected.downcase) : value.include?(expected)
      end
    end

    # The first attribute with a lowercase *name*, or -1.
    def source_attribute(name)
      index = 0
      while index < @attribute_count
        return index if same_name?(@name_from[index], @name_to[index], name)

        index += 1
      end
      -1
    end

    def word_at?(index, word, fold)
      pos = @value_from[index]
      to = @value_to[index]
      while pos < to
        pos += 1 while pos < to && whitespace?(@src.getbyte(pos))
        from = pos
        pos += 1 while pos < to && !whitespace?(@src.getbyte(pos))
        return true if from < pos && bytes_at?(from, pos, word, fold)
      end
      false
    end

    def bytes_at?(from, to, expected, fold)
      size = expected.bytesize
      return false unless to - from == size

      index = 0
      while index < size
        byte = @src.getbyte(from + index)
        other = expected.getbyte(index)
        if byte != other
          return false unless fold

          byte += 32 if byte >= 65 && byte <= 90
          other += 32 if other >= 65 && other <= 90
          return false if byte != other
        end
        index += 1
      end
      true
    end
  end
end
