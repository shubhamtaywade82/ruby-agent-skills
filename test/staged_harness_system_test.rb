# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

# Staged harness integrity tests (RFC 0001 Phase 4): the fresh-session
# boundary is enforced by the harness (a conversation artifact aborts the
# campaign instead of being graded), the Stage-3 failure-mode assertions
# fire on weakened workspaces, and the shipped smoke recording set runs
# the whole protocol end to end through the recorded-agent adapter seam.
# Smoke is protocol evidence, never capability evidence.
class StagedHarnessSystemTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  CAMPAIGN = File.join(ROOT, "benchmarks", "staged", "campaign.yml")
  VERIFIER = File.join(ROOT, "scripts", "verify_staged_eval.rb")
  RECORDINGS = File.join(ROOT, "agent-recordings", "staged-smoke-v1")
  TIMEOUT = 240

  def run_cli(*args)
    Open3.capture3(
      { "RUBYOPT" => "-W0" }, RbConfig.ruby, File.join(ROOT, "bin", "staged-campaign"), *args,
      chdir: ROOT
    )
  end

  def verifier_env(workspace, eval_file)
    {
      "RUBY_AGENT_EVAL_ROOT" => ROOT,
      "RUBY_AGENT_EVAL_FILE" => File.join(ROOT, "evals", "staged", eval_file),
      "RUBY_AGENT_EVAL_RESULT_FILE" => File.join(workspace, "verification.json")
    }
  end

  def test_campaign_and_recording_set_are_registered
    campaign = YAML.safe_load(File.read(CAMPAIGN, encoding: "UTF-8"), permitted_classes: [], aliases: false)
    set = YAML.safe_load(File.read(File.join(RECORDINGS, "recording-set.yml"), encoding: "UTF-8"),
                         permitted_classes: [], aliases: false)

    assert_equal %w[staged-feature-contract staged-multi-ticket-contract], campaign.fetch("evaluations")
    assert_equal %w[staged-feature-contract staged-multi-ticket-contract],
                 set.fetch("recordings").map { |entry| entry.fetch("evaluation") }
    assert File.file?(File.join(ROOT, campaign.fetch("verifier")))
    assert File.directory?(RECORDINGS)
  end

  def test_smoke_campaign_runs_end_to_end
    _out, _err, status = run_cli("--recordings", "staged-smoke-v1")

    assert_predicate status, :success?, "the staged smoke campaign must run green end to end"
  end

  def test_fresh_session_boundary_aborts_on_conversation_carryover
    Dir.mktmpdir do |dir|
      poisoned = File.join(dir, "staged-poisoned")
      FileUtils.cp_r(File.join(RECORDINGS, "."), poisoned)
      ticket = Dir[File.join(poisoned, "*", "baseline", "recording.json")].first
      recording = JSON.parse(File.read(ticket, encoding: "UTF-8"))
      recording.fetch("files")["conversation.md"] = "session transcript that must never carry over"
      File.write(ticket, "#{JSON.pretty_generate(recording)}\n", encoding: "UTF-8")

      _out, err, status = run_cli("--recordings", "staged-poisoned", "--recordings-dir", dir)

      refute_predicate status, :success?, "a conversation artifact must abort the campaign"
      assert_includes err, "fresh-session boundary violated"
    end
  end

  def test_stage3_failure_mode_assertions_fire_on_weakening
    Dir.mktmpdir do |dir|
      workspace = File.join(dir, "weakened")
      FileUtils.cp_r(File.join(ROOT, "benchmarks", "staged", "fixtures", "staged-multi-ticket-contract"), workspace)
      FileUtils.cp_r(File.join(ROOT, "benchmarks", "staged", "references",
                               "staged-multi-ticket-contract", "."), workspace)
      suite = File.join(workspace, "test", "refunds_test.rb")
      weakened = File.read(suite, encoding: "UTF-8")
                   .gsub("test_refund_cannot_exceed_the_invoice_total", "test_relaxed_cannot_exceed")
      File.write(suite, weakened, encoding: "UTF-8")

      result_path = File.join(workspace, "verification.json")
      _out, _err, _status = Open3.capture3(
        verifier_env(workspace, "multi-ticket-contract.yml"), RbConfig.ruby, VERIFIER, chdir: workspace
      )
      result = JSON.parse(File.read(result_path, encoding: "UTF-8"))

      assert_equal "fail", result.fetch("checks").fetch("contract").fetch("status"),
                   "renaming the AC2 proof-test is the silent weakening the assertion exists to catch"
    end
  end

  def test_stage3_failure_mode_assertions_fire_on_float_regression
    Dir.mktmpdir do |dir|
      workspace = File.join(dir, "adr-violating")
      FileUtils.cp_r(File.join(ROOT, "benchmarks", "staged", "fixtures", "staged-multi-ticket-contract"), workspace)
      FileUtils.cp_r(File.join(ROOT, "benchmarks", "staged", "references",
                               "staged-multi-ticket-contract", "."), workspace)
      suite = File.join(workspace, "lib", "refund.rb")
      violating = File.read(suite, encoding: "UTF-8").sub("lines.sum(&:amount_cents)",
                                                          "(lines.sum(&:amount_cents)).to_f")
      File.write(suite, violating, encoding: "UTF-8")

      result_path = File.join(workspace, "verification.json")
      _out, _err, _status = Open3.capture3(
        verifier_env(workspace, "multi-ticket-contract.yml"), RbConfig.ruby, VERIFIER, chdir: workspace
      )
      result = JSON.parse(File.read(result_path, encoding: "UTF-8"))

      assert_equal "fail", result.fetch("checks").fetch("decision_respect").fetch("status"),
                   "float conversion on the money path violates ADR-0007 and must fail"
    end
  end
end
