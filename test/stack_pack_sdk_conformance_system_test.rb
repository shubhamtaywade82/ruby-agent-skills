# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

# SDK conformance contract tests for the SDLC Stack Pack surface (Surface B of
# RFC 0001, Phase 2). The proposed agentic-sdlc-kit Stack Pack SDK resolves a
# technology pack through six methods: detect / contributeProfile /
# resolveCommands / getRules / getSkills / getVerificationChecks. These tests
# resolve the same real data from stack-pack/manifest.yml and assert
# completeness, so conformance is verifiable pack-side before any kit-side
# adapter ships. The CLI wrapper bin/stack-pack-verify performs the same
# resolution and runs in CI (the stack-pack-contract job in validate.yml).
module StackPackSdkConformanceSupport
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

  def run_cli(root)
    script = File.join(ROOT, "bin", "stack-pack-verify")
    Open3.capture3(RbConfig.ruby, script, "--root", root, chdir: ROOT)
  end
end

# Six-method data resolution from the declarative manifest.
class StackPackSdkDataConformanceTest < Minitest::Test
  include StackPackSdkConformanceSupport

  def setup
    @manifest = load_manifest
  end

  def test_detect_resolves_relative_in_tree_markers
    markers = @manifest.fetch("detection").fetch("markers")

    refute_empty markers
    bad = markers.select do |marker|
      path = marker.fetch("path")
      path.start_with?("/") || path.split("/").include?("..")
    end

    assert_empty bad, "marker paths must be relative and in-tree"
  end

  def test_contribute_profile_resolves_language_and_runtimes
    assert_equal "ruby", @manifest.fetch("language")

    runtimes = @manifest.fetch("runtimes")

    assert_match(/\A>=\s*\d+\.\d+/, runtimes.fetch("ruby").to_s)
    assert_match(/\A>=\s*\d+\.\d+/, runtimes.fetch("rails").to_s)
  end

  def test_contribute_profile_resolves_conventions_and_defaults
    conventions = @manifest.fetch("profile").fetch("conventions")
    defaults = @manifest.fetch("profile").fetch("defaults")

    assert_operator conventions.length, :>=, 3,
                    "the Rails AI operating conventions must carry through"
    assert(conventions.all? { |entry| !entry.to_s.strip.empty? })
    %w[test_command system_test_command].each do |key|
      refute_empty defaults.fetch(key).to_s, "profile default #{key} must resolve"
    end
  end

  def test_resolve_commands_declares_unique_complete_command_records
    commands = @manifest.fetch("commands")
    ids = commands.map { |entry| entry.fetch("id") }

    assert_equal ids.uniq, ids, "command ids must be unique"
    missing = commands.reject { |command| File.file?(repo_file(command.fetch("exec"))) }

    assert_empty missing, "command execs must resolve in this repository"
  end

  def test_resolve_commands_run_in_consumer_projects_with_purpose
    commands = @manifest.fetch("commands")

    assert(commands.all? { |command| command.fetch("runs_in") == "consumer-project" })
    assert(commands.all? { |command| !command.fetch("purpose").to_s.empty? })
  end

  def test_get_rules_resolves_the_rule_documents
    rules = @manifest.fetch("rules")

    assert_equal %w[AGENTS.md router/ROUTING.md], rules.sort
    missing = rules.reject { |path| File.file?(repo_file(path)) }

    assert_empty missing, "rule documents must exist in this repository"
  end

  def test_get_skills_points_at_the_single_source_of_truth
    skills = @manifest.fetch("skills")

    assert_equal "skill-manifest.yml", skills.fetch("manifest")
    assert File.file?(repo_file("skill-manifest.yml"))
  end

  def test_get_skills_resolves_with_manifest_to_disk_parity
    skill_manifest = YAML.safe_load(
      File.read(repo_file("skill-manifest.yml"), encoding: "UTF-8"),
      permitted_classes: [],
      aliases: false
    )
    manifest_entries = skill_manifest.fetch("skills").length
    on_disk = Dir[File.join(ROOT, "skills", "*", "SKILL.md")].length

    assert_predicate on_disk, :positive?, "no skills on disk"
    assert_equal on_disk, manifest_entries,
                 "getSkills() data parity: manifest entries must equal on-disk skills"
  end

  def test_get_skills_mcp_tools_mirror_the_mcp_server_surface
    mcp = @manifest.fetch("skills").fetch("mcp")
    tools_source = File.read(
      repo_file("lib/ruby_agent_skills/mcp_server/tools.rb"), encoding: "UTF-8"
    )
    server_tools = tools_source.scan(/tool_spec\("([a-z_]+)"/).flatten

    assert File.file?(repo_file(mcp.fetch("server")))
    assert_equal server_tools.sort, Array(mcp.fetch("tools")).sort,
                 "manifest mcp tools must mirror the MCP server TOOL_SPECS surface"
  end

  def test_get_verification_checks_resolve_to_real_artifacts
    verification = @manifest.fetch("verification")

    refute_empty verification.fetch("checks")
    missing = verification.fetch("checks").reject do |check|
      File.file?(repo_file(check.fetch("exec")))
    end

    assert_empty missing, "verification check execs must resolve in this repository"
  end

  def test_get_verification_checks_reference_the_suite_and_corpus
    verification = @manifest.fetch("verification")

    assert File.directory?(repo_file(verification.fetch("system_tests")))
    assert File.directory?(repo_file(verification.fetch("evaluation_cases")))
  end
end

# The CLI wrapper and the gate/CI wiring that run the same resolution.
class StackPackSdkSurfaceConformanceTest < Minitest::Test
  include StackPackSdkConformanceSupport

  SDK_METHODS = %w[
    detect() contributeProfile() resolveCommands() getRules() getSkills()
    getVerificationChecks()
  ].freeze

  def test_cli_wrapper_is_executable_like_the_other_bin_scripts
    cli = File.join(ROOT, "bin", "stack-pack-verify")

    assert File.file?(cli)
    assert File.executable?(cli), "bin/stack-pack-verify must carry the executable bit"
  end

  def test_cli_wrapper_reports_every_sdk_method_and_passes
    stdout, _stderr, status = run_cli(ROOT)

    assert_predicate status, :success?, "bin/stack-pack-verify failed"
    assert(SDK_METHODS.all? { |method| stdout.include?(method) })
    assert_includes stdout, "PASSED"
  end

  def test_cli_wrapper_fails_closed_on_a_missing_manifest
    Dir.mktmpdir do |dir|
      _stdout, _stderr, status = run_cli(dir)

      refute_predicate status, :success?,
                       "expected failure for a directory without a stack-pack manifest"
    end
  end

  def test_validator_registers_the_conformance_self_check_and_test
    validate = File.read(File.join(ROOT, "bin", "validate"))

    assert_includes validate, "bin/stack-pack-verify"
    assert_includes validate, "test/stack_pack_sdk_conformance_system_test.rb"
  end

  def test_ci_declares_the_stack_pack_contract_job
    workflow = File.read(File.join(ROOT, ".github", "workflows", "validate.yml"))

    assert_includes workflow, "stack-pack-contract"
    assert_includes workflow, "bin/stack-pack-verify"
  end
end
