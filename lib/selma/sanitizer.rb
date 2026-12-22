# frozen_string_literal: true

require "selma/coercion"
require "selma/tags"
require "selma/sanitizer/config"
require "selma/sanitizer/policy"

module Selma
  class Sanitizer
    # The Hash this sanitizer was built from.
    attr_reader :config

    # The compiled form of the config, which later changes to the Hash do not affect.
    attr_reader :policy # :nodoc:

    def initialize(config = Config::DEFAULT)
      @config = Coercion.hash(config)
      @policy = Policy.new(@config)
    end

  end
end
