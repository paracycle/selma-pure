# frozen_string_literal: true

module Selma
  class HTML
    # The end tag a handler's `on_end_tag` is called with.
    class EndTag < Unit
      def tag_name
        require_live!
        utf8(@engine.end_tag_name)
      end
    end
  end
end
