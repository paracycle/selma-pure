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
      @policy = policy_for(@config)
    end

    def inspect
      Kernel.instance_method(:to_s).bind_call(self)
    end

    private

    # How many configs to keep compiled.
    KEPT_POLICIES = 16
    private_constant :KEPT_POLICIES

    # A config that is frozen through and through, like the ones that come with Selma, is compiled once per Ractor.
    # The Hash that is remembered keeps the config alive, so nothing else can take its identity.
    def policy_for(config)
      return Policy.new(config) unless Ractor.shareable?(config)

      policies = Ractor.current[:selma_policies] ||= {}.compare_by_identity
      policies[config] || begin
        policies.clear if policies.size >= KEPT_POLICIES
        policies[config] = Policy.new(config)
      end
    end
  end
end
