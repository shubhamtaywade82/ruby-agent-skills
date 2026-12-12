# frozen_string_literal: true

require "minitest/autorun"
require "yaml"

# Contract tests for the SDLC Stack Pack manifest (Surface B of RFC 0001):
# stack-pack/manifest.yml, the declarative data file the kit
# (agentic-sdlc-kit) consumes through its Stack Pack SDK adapter. The schema
# is documented in docs/STACK_PACK_SCHEMA.md and enforced pack-side by
# scripts/audit_stack_pack_manifest.rb, which bin/validate runs. The
# manifest is pure data: no executable content ships to the kit, and the
# pack id is deliberately decoupled from the repository name (the rename, if
# approved, is Phase 5 of the RFC alone).
module StackPackManifestSupport
  ROOT = File.expand_path("..", __dir__)
  MANIFEST_PATH = File.join(ROOT, "stack-pack", "manifest.yml")

  private

  def load_manifest
    YAML.safe_load(
      File.read(MANIFEST_PATH, encoding: "UTF-8"), permitted_classes: [], aliases: false
    )
  end

  def repo_file(relative)
    File.join(ROOT, relative)
  end
end

class StackPackManifestContractTest < Minitest::Test
  include StackPackManifestSupport

  def setup
    @manifest = load_manifest
  end

  def test_manifest_exists_and_parses_as_pure_data
    assert File.file?(MANIFEST_PATH), "stack-pack/manifest.yml is missing"
    assert_kind_of Hash, @manifest
  end

  def test_manifest_declares_api_version_1_and_technology_pack_kind
    assert_equal 1, @manifest.fetch("api_version")
    assert_equal "technology-pack", @manifest.fetch("kind")
  end

  def test_manifest_declares_stable_pack_id_decoupled_from_repo_name
    assert_equal "agentic-rails-pack", @manifest.fetch("id")
  end

  def test_manifest_top_level_key_set_is_closed
    expected = %w[api_version kind id display language runtimes detection]
    expected += %w[profile commands rules skills]
    expected += %w[verification compatibility distribution]

    assert_equal expected.sort, @manifest.keys.sort
  end

  def test_manifest_declares_language_and_runtime_constraints
    assert_equal "ruby", @manifest.fetch("language")

    runtimes = @manifest.fetch("runtimes")

    assert_equal ">= 3.2", runtimes.fetch("ruby")
    assert_equal ">= 7.0", runtimes.fetch("rails")
  end

  def test_detection_markers_are_relative_paths_with_optional_content_probes
    markers = @manifest.fetch("detection").fetch("markers")

    assert_equal 3, markers.length
    markers.each do |marker|
      path = marker.fetch("path")
      refute path.start_with?("/"), "marker path must be relative: #{path}"
      next unless marker.key?("contains")

      refute_empty marker.fetch("contains")
    end
  end

  def test_commands_resolve_to_existing_repo_scripts_and_run_in_consumer_projects
    command_ids = @manifest.fetch("commands").map { |entry| entry.fetch("id") }

    assert_equal %w[runtime-profile verify-change].sort, command_ids.sort
    @manifest.fetch("commands").each do |command|
      exec = command.fetch("exec")
      assert File.file?(repo_file(exec)), "command exec missing: #{exec}"
      assert_equal "consumer-project", command.fetch("runs_in")
    end
  end

  def test_rules_paths_exist_in_this_repository
    @manifest.fetch("rules").each do |rule_path|
      assert File.file?(repo_file(rule_path)), "rule path missing: #{rule_path}"
    end
  end

  def test_skills_surface_points_at_the_single_source_of_truth
    skills = @manifest.fetch("skills")

    assert_equal "skill-manifest.yml", skills.fetch("manifest")
    assert File.file?(repo_file("skill-manifest.yml"))
  end

  def test_skills_manifest_declares_schema_version_3
    skill_manifest = YAML.safe_load(
      File.read(repo_file("skill-manifest.yml"), encoding: "UTF-8"),
      permitted_classes: [],
      aliases: false
    )

    assert_equal 3, skill_manifest.fetch("schema_version")
  end

  def test_skills_mcp_surface_resolves_to_the_repo_server_and_tools
    mcp = @manifest.fetch("skills").fetch("mcp")
    expected_tools = %w[list_skills get_skill route_prompt list_companions route_cross_pack]

    assert File.file?(repo_file(mcp.fetch("server")))
    assert_equal expected_tools.sort, Array(mcp.fetch("tools")).sort
  end

  def test_verification_checks_resolve_to_existing_repo_artifacts
    verification = @manifest.fetch("verification")

    verification.fetch("checks").each do |check|
      check_exec = check.fetch("exec")
      assert File.file?(repo_file(check_exec)), "check exec missing: #{check_exec}"
    end
    assert File.directory?(repo_file(verification.fetch("system_tests")))
    assert File.directory?(repo_file(verification.fetch("evaluation_cases")))
  end

  def test_compatibility_declares_the_stack_pack_sdk_range
    sdk = @manifest.fetch("compatibility").fetch("sdk")

    assert_equal "agentic-sdlc-kit/stack-pack-sdk", sdk.fetch("name")
    assert_equal ">= 1.0", sdk.fetch("version")
  end

  def test_distribution_declares_the_current_git_home_and_release_discipline
    distribution = @manifest.fetch("distribution")

    assert_equal "https://github.com/shubhamtaywade82/ruby-agent-skills", distribution.fetch("git")
    assert_equal "vX.Y.Z", distribution.fetch("release_tag_format")
    assert_equal "SHA256SUMS", distribution.fetch("checksums")
  end

  def test_validator_invokes_the_stack_pack_audit_and_this_system_test
    validate = File.read(File.join(ROOT, "bin", "validate"))

    assert_includes validate, "scripts/audit_stack_pack_manifest.rb"
    assert_includes validate, "test/stack_pack_manifest_system_test.rb"
  end
end
