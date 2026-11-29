#!/usr/bin/env ruby
# frozen_string_literal: true

ROOT = File.expand_path("..", __dir__)
workflow_files = Dir[File.join(ROOT, ".github", "workflows", "*.yml")].sort

abort "no GitHub Actions workflow files found" if workflow_files.empty?

errors = []
checkout_usages = []

# A commit-SHA pin is accepted only with a trailing "# vN.N.N" comment naming the
# release it was resolved from. That comment is the only thing this audit can read.
CHECKOUT_USE = /actions\/checkout@(?<ref>[^\s#]+)(?:\s+#\s*(?<comment>v\d+(?:\.\d+){0,2}))?/

workflow_files.each do |path|
  rel = path.delete_prefix(ROOT + "/")
  File.read(path, encoding: "UTF-8").each_line do |line|
    next if line.lstrip.start_with?("#")

    match = CHECKOUT_USE.match(line) or next
    ref = match[:ref]
    version = ref.match?(/\A\h{40}\z/) ? match[:comment] : ref
    if version.nil?
      errors << "#{rel}: actions/checkout pinned to #{ref} has no version comment; add # vN.N.N so the runtime can be checked"
      next
    end
    checkout_usages << [rel, ref, version]
    major = version.delete_prefix("v").split(".").first.to_i
    errors << "#{rel}: actions/checkout must use Node 24-compatible v5+; found #{version}" if major < 5
  end
end

errors << "no actions/checkout usage found in workflows" if checkout_usages.empty?

puts "CI toolchain audit"
checkout_usages.each { |rel, ref, version| puts "  #{rel}: actions/checkout #{ref} (#{version})" }

if errors.any?
  errors.each { |error| warn "ERROR: #{error}" }
  abort "#{errors.length} CI toolchain audit error(s)"
end

puts "CI toolchain audit passed."
