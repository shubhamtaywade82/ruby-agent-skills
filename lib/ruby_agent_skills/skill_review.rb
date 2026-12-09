# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "time"
require "yaml"

module RubyAgentSkills
  # Builds bounded ReviewUnit descriptors from skill-manifest.yml and maintains
  # the deterministic incremental skill-review cursor (RAS-001..RAS-005).
  module SkillReview
    DEPRECATED_FAMILIES = %w[typescript react-typescript].freeze
    RUBRIC_VERSION = "rails-skills-v1"
    REVIEW_PROFILE = "ruby-rails-skills"
    MAX_CONTEXT_FILES = 15

    module_function

    def active_inventory(root:)
      manifest = load_yaml(File.join(root, "skill-manifest.yml"))
      retired = manifest.fetch("retired_skills", {}).keys
      relocated = manifest.fetch("relocated_skills", {}).keys
      excluded = (retired + relocated).to_set

      manifest.fetch("skills", {}).each_with_object([]) do |(id, entry), out|
        next if excluded.include?(id) || DEPRECATED_FAMILIES.include?(entry["family"])

        unit = build_review_unit(root: root, skill_id: id, source_sha: "HEAD", manifest: manifest)
        out << {
          "id" => id,
          "family" => entry["family"],
          "primaryPath" => unit.fetch("primaryPaths").first,
          "unitHash" => unit.fetch("unitHash")
        }
      end.sort_by { |e| e.fetch("id") }
    end

    def build_review_unit(root:, skill_id:, source_sha:, manifest: nil)
      manifest ||= load_yaml(File.join(root, "skill-manifest.yml"))
      entry = manifest.fetch("skills").fetch(skill_id) { raise KeyError, "unknown skill: #{skill_id}" }
      primary = entry.fetch("path")
      primary_abs = File.join(root, primary)
      raise ArgumentError, "missing primary skill file: #{primary}" unless File.file?(primary_abs)

      refs = skill_references(root, primary)
      evals = matching_evals(root, skill_id)
      context_paths = (refs + evals).uniq.first(MAX_CONTEXT_FILES)

      {
        "id" => skill_id,
        "kind" => "skill-library",
        "sourceSha" => source_sha,
        "unitHash" => compute_unit_hash(root, [primary] + context_paths),
        "primaryPaths" => [primary],
        "contextPaths" => context_paths,
        "reviewProfile" => REVIEW_PROFILE,
        "rubricVersion" => RUBRIC_VERSION,
        "maxFiles" => 1 + context_paths.length,
        "maxInputTokens" => 24_000
      }
    end

    def select_next_from_catalog(catalog:, ledger_path:, skill_id: nil)
      raise ArgumentError, "catalog is empty" if catalog.empty?

      if skill_id && !skill_id.empty?
        return catalog.find { |item| item["id"] == skill_id } ||
               raise(KeyError, "skill #{skill_id} is not in active inventory")
      end

      units = load_ledger(ledger_path).fetch("units", {})
      never_reviewed = catalog.select { |item| units.dig(item["id"], "status") != "completed" }
      return never_reviewed.min_by { |item| item["id"] } unless never_reviewed.empty?

      changed = catalog.select { |item| units.dig(item["id"], "unitHash") != item["unitHash"] }
      return changed.min_by { |item| item["id"] } unless changed.empty?

      catalog.min_by { |item| [units.dig(item["id"], "lastReviewedAt").to_s, item["id"]] }
    end

    def load_ledger(path)
      return default_ledger unless path && File.file?(path)

      data = JSON.parse(File.read(path, encoding: "UTF-8"))
      data.is_a?(Hash) && data["units"].is_a?(Hash) ? data : default_ledger
    end

    def record_completion(ledger_path:, skill_id:, source_sha:, unit_hash:, finding_count: 0, reviewed_at: nil)
      ledger = load_ledger(ledger_path)
      now = reviewed_at || Time.now.utc.iso8601
      ledger["lastCompletedUnit"] = skill_id
      ledger["units"][skill_id] = {
        "reviewedSha" => source_sha,
        "unitHash" => unit_hash,
        "rubricVersion" => RUBRIC_VERSION,
        "lastReviewedAt" => now,
        "status" => "completed",
        "findingCount" => finding_count.to_i
      }
      FileUtils.mkdir_p(File.dirname(ledger_path))
      tmp = "#{ledger_path}.tmp.#{Process.pid}"
      File.write(tmp, "#{JSON.pretty_generate(ledger)}\n", encoding: "UTF-8")
      File.rename(tmp, ledger_path)
      ledger
    end

    def skill_references(root, primary_rel)
      refs_dir = File.join(root, File.dirname(primary_rel), "references")
      return [] unless File.directory?(refs_dir)

      Dir[File.join(refs_dir, "*.md")].sort.map { |abs| abs.delete_prefix("#{root}/") }
    end

    def matching_evals(root, skill_id)
      candidate = File.join("evals", "#{skill_id}.yml")
      return [candidate] if File.file?(File.join(root, candidate))

      rails_candidate = File.join("evals", "rails", "#{skill_id.delete_prefix('rails-')}.yml")
      File.file?(File.join(root, rails_candidate)) ? [rails_candidate] : []
    end

    def compute_unit_hash(root, rel_paths)
      digest = Digest::SHA256.new
      rel_paths.sort.each do |rel|
        abs = File.join(root, rel)
        next unless File.file?(abs)

        digest.update(rel)
        digest.update("\0")
        digest.update(File.binread(abs))
      end
      digest.hexdigest
    end

    def load_yaml(path)
      YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [], aliases: false)
    end

    def default_ledger
      {
        "schemaVersion" => 1,
        "reviewProtocol" => "rails-skill-review-v1",
        "lastCompletedUnit" => nil,
        "units" => {}
      }
    end
  end
end
