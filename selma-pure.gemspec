# frozen_string_literal: true

require_relative "lib/selma/version"

Gem::Specification.new do |spec|
  spec.name = "selma-pure"
  spec.version = Selma::VERSION
  spec.authors = ["Ufuk Kayserilioglu", "Garen J. Torikian"]
  spec.summary = "Selma without a native extension: an HTML sanitizer and rewriter driven by CSS selectors."
  spec.description = "A pure Ruby port of the Selma gem and of the part of lol-html it uses, with the same API and output."
  spec.licenses = ["MIT", "BSD-3-Clause"]

  # String#bytesplice with a range of its source
  spec.required_ruby_version = ">= 3.3"

  spec.files = ["LICENSE.txt", "README.md"] + Dir.glob("lib/**/*.rb", base: __dir__)
  spec.require_paths = ["lib"]
  spec.metadata = { "rubygems_mfa_required" => "true" }
end
