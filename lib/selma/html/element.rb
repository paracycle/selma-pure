# frozen_string_literal: true

module Selma
  class HTML
    # The element a handler's `handle_element` is called with.
    class Element < Unit
      def initialize(engine, serial, ancestry, node) # :nodoc:
        super(engine, serial)
        @ancestry = ancestry
        @node = node
      end

      def tag_name
        require_live("tag_name")
        utf8(@engine.element_name)
      end

      def tag_name=(name)
        name = Coercion.utf8(name)
        require_live("set_tag_name")
        error = @engine.rename_element(name)
        raise error if error
      end

      def self_closing?
        require_live("is_self_closing")
        @engine.self_closing
      end

      def [](name)
        name = Coercion.utf8(name)
        require_live!
        index = @engine.find_attribute(name.b)
        index < 0 ? nil : utf8(@engine.attribute_value(index).dup)
      end

      def []=(name, value)
        name = Coercion.utf8(name)
        value = Coercion.utf8(value)
        require_live("tag_name")
        error = @engine.set_attribute(name.b, value.b)
        raise "AttributeNameError: #{error}" if error

        value.dup
      end

      def has_attribute?(name)
        name = Coercion.utf8(name)
        require_live("is_self_closing")
        @engine.find_attribute(name.b) >= 0
      end

      def remove_attribute(name)
        name = Coercion.utf8(name)
        @engine.remove_attribute(name.b) if live?
        nil
      end

      # Names, in lowercase, with their values. The last of several attributes with the same name wins.
      def attributes
        attributes = {}
        return attributes unless live?

        index = 0
        while index < @engine.attribute_count
          attributes[utf8(@engine.attribute_name(index))] = utf8(@engine.attribute_value(index).dup)
          index += 1
        end
        attributes
      end

      # The byte ranges of an attribute's name and value in the source, or nil when the attribute is not there, was
      # written or changed by a handler, or has no value.
      def attribute_source_location(name)
        name = Coercion.utf8(name).downcase.b
        return unless live?

        index = 0
        while index < @engine.attribute_count
          if @engine.attribute_name(index) == name
            source = @engine.attribute_source(index)
            return if source.nil? || source[2] < 0

            return { name: source[0]...source[1], value: source[2]...source[3] }
          end
          index += 1
        end
        nil
      end

      # Names of the elements this one is in, outermost first.
      def ancestors
        @ancestry.names_to(@node)
      end

      def before(text, as:)
        insert(:insert_before, text, as)
      end

      def after(text, as:)
        insert(:insert_after, text, as)
      end

      def prepend(text, as:)
        insert(:prepend, text, as)
      end

      def append(text, as:)
        insert(:append, text, as)
      end

      def set_inner_content(text, as:)
        insert(:replace_content, text, as)
      end

      def remove
        @engine.remove_element if live?
        nil
      end

      def remove_and_keep_content
        require_live!
        @engine.remove_tags
        nil
      end

      def removed?
        require_live("is_removed")
        @engine.removed
      end

      def available?
        !removed?
      end

      private

      def insert(operation, text, as)
        require_live!
        @engine.public_send(operation, content_for(text, as)[1])
        nil
      end
    end
  end
end
