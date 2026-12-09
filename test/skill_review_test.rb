# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require "fileutils"

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "ruby_agent_skills/skill_review"

class SkillReviewTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_enumerates_active_skills_from_manifest_excluding_deprecated
    catalog = RubyAgentSkills::SkillReview.active_inventory(root: ROOT)
    names = catalog.map { |entry| entry.fetch("id") }

    assert_includes names, "rails-active-record"
    assert_includes names, "ruby-clean-code"
    refute_includes names, "typescript-core-engineering"
    refute_includes names, "react-component-engineering"
    assert_operator catalog.length, :>=, 90
  end

  def test_builds_bounded_review_unit_compatible_with_ci_agent
    unit = RubyAgentSkills::SkillReview.build_review_unit(
      root: ROOT,
      skill_id: "rails-active-record",
      source_sha: "0123456789abcdef0123456789abcdef01234567"
    )

    assert_equal "rails-active-record", unit.fetch("id")
    assert_equal "skill-library", unit.fetch("kind")
    assert_equal "ruby-rails-skills", unit.fetch("reviewProfile")
    assert_equal ["skills/rails-active-record/SKILL.md"], unit.fetch("primaryPaths")
    assert_kind_of Array, unit.fetch("contextPaths")
    assert_match(/\A[0-9a-f]{64}\z/, unit.fetch("unitHash"))
    unit.fetch("primaryPaths").concat(unit.fetch("contextPaths")).each do |rel|
      assert File.file?(File.join(ROOT, rel)), "expected context path to exist: #{rel}"
    end
  end

  def test_selects_never_reviewed_then_changed_then_oldest_and_records_completion
    catalog = [
      { "id" => "alpha", "unitHash" => "h1" },
      { "id" => "beta", "unitHash" => "h2" },
      { "id" => "gamma", "unitHash" => "h3" }
    ]

    Dir.mktmpdir do |dir|
      ledger_path = File.join(dir, "ledger.json")
      first = RubyAgentSkills::SkillReview.select_next_from_catalog(catalog: catalog, ledger_path: ledger_path)
      assert_equal "alpha", first.fetch("id")

      RubyAgentSkills::SkillReview.record_completion(
        ledger_path: ledger_path,
        skill_id: "alpha",
        source_sha: "sha1",
        unit_hash: "h1",
        finding_count: 0,
        reviewed_at: "2026-12-01T00:00:00Z"
      )
      RubyAgentSkills::SkillReview.record_completion(
        ledger_path: ledger_path,
        skill_id: "beta",
        source_sha: "sha1",
        unit_hash: "old-h2",
        finding_count: 1,
        reviewed_at: "2026-12-02T00:00:00Z"
      )

      second = RubyAgentSkills::SkillReview.select_next_from_catalog(catalog: catalog, ledger_path: ledger_path)
      assert_equal "gamma", second.fetch("id")

      RubyAgentSkills::SkillReview.record_completion(
        ledger_path: ledger_path,
        skill_id: "gamma",
        source_sha: "sha1",
        unit_hash: "h3",
        finding_count: 0,
        reviewed_at: "2026-12-03T00:00:00Z"
      )

      third = RubyAgentSkills::SkillReview.select_next_from_catalog(catalog: catalog, ledger_path: ledger_path)
      assert_equal "beta", third.fetch("id")
    end
  end
end
