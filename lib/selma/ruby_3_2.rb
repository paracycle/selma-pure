# frozen_string_literal: true

module Selma
  # String#bytesplice takes a range of its source since Ruby 3.3. Files that need it use this with Ruby 3.2 only, so newer
  # ones never see it.
  module SourceRange # :nodoc:
    refine String do
      def bytesplice(index, length, source, from = 0, size = source.bytesize)
        super(index, length, source.byteslice(from, size))
      end
    end
  end
end
