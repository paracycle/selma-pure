# frozen_string_literal: true

require "selma"
require_relative "inputs"
require_relative "../../test/benchmark/selma_config"

module Benchmarks
  class << self
    # Job => rewriter
    def rewriters
      {
        "sanitize" => Selma::Rewriter.new(sanitizer: Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED)),
        "rewrite" => Selma::Rewriter.new(sanitizer: nil, handlers: [
          SelmaConfig::HrefHandler.new, SelmaConfig::SpanHandler.new, SelmaConfig::ImgHandler.new
        ]),
      }
    end
  end
end
