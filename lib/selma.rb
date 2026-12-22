# frozen_string_literal: true

if ENV.fetch("DEBUG", false)
  require "amazing_print"
  require "debug"
end

require "selma/sanitizer"
require "selma/html"
require "selma/rewriter"
require "selma/selector"
