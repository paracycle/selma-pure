# frozen_string_literal: true

module Selma
  class Engine
    # The names of the elements a handler has seen open, as a tree in which every node knows its parent. An Element can
    # hold on to its node and still name its ancestors after the rewrite has moved on.
    class Ancestry # :nodoc:
      attr_reader :top

      def initialize
        @names = []
        @parents = []
        @ignored = []
        @top = -1
        @pinned = -1
      end

      def initialize_copy(other)
        @names = @names.dup
        @parents = @parents.dup
        @ignored = @ignored.dup
      end

      def clear
        @names.clear
        @parents.clear
        @ignored.clear
        @top = -1
      end

      # *ignored* holds a bit for every handler that ignores the text in an element of this name.
      def push(name, ignored)
        parent = @top
        @ignored << (parent < 0 ? ignored : @ignored[parent] | ignored)
        @names << name
        @parents << parent
        @top = @names.size - 1
      end

      # Selma pops whatever is on top, also when that is not the element that was closed.
      def pop
        node = @top
        return if node < 0

        @top = @parents[node]
        return if node <= @pinned || node != @names.size - 1

        @names.pop
        @parents.pop
        @ignored.pop
      end

      # Keeps the current node for an Element.
      def pin
        @pinned = @top if @top > @pinned
        @top
      end

      def pinned?
        @pinned >= 0
      end

      def ignored
        @top < 0 ? 0 : @ignored[@top]
      end

      def names_to(node)
        names = []
        while node >= 0
          names << String.new(@names[node], encoding: Encoding::UTF_8)
          node = @parents[node]
        end
        names.reverse!
      end
    end
  end
end
