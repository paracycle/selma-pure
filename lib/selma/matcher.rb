# frozen_string_literal: true

require "selma/tags"

module Selma
  # Selectors compiled for matching one start tag at a time.
  #
  # Every compound of every selector is a node with a number. An open element carries two sets of nodes to try on its
  # children and on all its descendants, and the roots are tried on every element. All sets are integer bit masks, which
  # Ruby turns into bignums when there are more nodes or handlers than fit into a Fixnum.
  class Matcher # :nodoc:
    attr_reader :roots, :certain, :possible, :tag_tests, :attribute_tests, :element_bits, :text_bits, :child_nodes,
      :descendant_nodes, :combines, :counts_children, :counts_types

    def initialize
      @roots = 0
      @tag_tests = []
      @attribute_tests = []
      @element_bits = []
      @text_bits = []
      @child_nodes = []
      @descendant_nodes = []
      @combines = false
      @counts_children = false
      @counts_types = false
    end

    # Matching any of *alternatives* turns on *element_bits* and *text_bits*.
    def add(alternatives, element_bits, text_bits)
      alternatives.each do |compounds|
        parent = nil
        compounds.each do |combinator, tag_tests, attribute_tests|
          node = add_node(tag_tests, attribute_tests)
          @combines ||= !combinator.nil?
          case combinator
          when :child then @child_nodes[parent] |= 1 << node
          when :descendant then @descendant_nodes[parent] |= 1 << node
          else @roots |= 1 << node
          end
          parent = node
        end
        @element_bits[parent] = element_bits
        @text_bits[parent] = text_bits
      end
    end

    # Splits the nodes per tag: those that match every such tag, and those that need a closer look.
    def finish
      @certain = Array.new(Tags::NAMES.size + 1, 0)
      @possible = Array.new(Tags::NAMES.size + 1, 0)
      @tag_tests.each_with_index do |tests, node|
        named = tests.find { |negated, kind| kind == :name && !negated }
        (named ? [named[3]] : @certain.each_index).each do |tag|
          verdict = judge(tests, tag)
          next if verdict == :no

          (verdict == :yes && @attribute_tests[node].empty? ? @certain : @possible)[tag] |= 1 << node
        end
      end
      self
    end

    private

    def add_node(tag_tests, attribute_tests)
      tests = tag_tests.map { |negated, kind, *operands| normalize(negated, kind, operands) }
      @counts_children ||= tests.any? { |test| test[1] == :nth_child }
      @counts_types ||= tests.any? { |test| test[1] == :nth_of_type }
      @tag_tests << tests
      @attribute_tests << attribute_tests
      @element_bits << 0
      @text_bits << 0
      @child_nodes << 0
      @descendant_nodes << 0
      @tag_tests.size - 1
    end

    # lol-html compares names by a hash in which a leading `1` counts for nothing, so `\31 a` selects `<a>`.
    def normalize(negated, kind, operands)
      return [negated, kind, *operands] unless kind == :name

      name = operands[0].downcase
      name = name.sub(/\A1+/, "") if hashable?(name)
      [negated, :name, name, Tags.index(name)]
    end

    def hashable?(name)
      return false unless name.match?(/\A[a-z1-6]+\z/)

      hash = 0
      name.each_byte do |byte|
        return false if hash >> 59 != 0

        hash = (hash << 5) | (byte >= 97 ? byte - 91 : byte - 49)
      end
      true
    end

    def judge(tests, tag)
      verdict = :yes
      tests.each do |negated, kind, _name, index|
        case kind
        when :any then return :no if negated
        when :never then return :no unless negated
        when :name
          if index == Tags::UNKNOWN && tag == Tags::UNKNOWN
            verdict = :maybe
          elsif (index == tag) == negated
            return :no
          end
        else
          verdict = :maybe
        end
      end
      verdict
    end
  end

  private_constant :Matcher
end
