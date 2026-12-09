# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/ruby_agent_skills/fixture_test_run"

# The workspace test file is agent-editable. These tests pin three layers:
# the pure preservation comparison, the copy-based grading path, and the Rails
# verifier's `tests` check, which must fail a workspace test that weakened an
# original fixture assertion.
class FixtureTestRunTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURE = "active-record-contract"
  TEST_FILE = "test/test_solution.rb"
  EVAL_FILE = File.join(ROOT, "evals", "rails", "active-record-contract.yml")
  VERIFIER = File.join(ROOT, "scripts", "verify_rails_eval.rb")
  REFERENCE_LIB = File.join(ROOT, "benchmarks", "rails", "references", FIXTURE, "lib", "solution.rb")
  ORIGINAL_ASSERTION = "    assert_equal [42], writer.events\n"

  def pristine
    @pristine ||= File.binread(File.join(ROOT, "benchmarks", "rails", "fixtures", FIXTURE, TEST_FILE))
  end

  def preserves?(submitted)
    RubyAgentSkills::FixtureTestRun.preserves_pristine?(pristine, submitted)
  end

  def test_identical_file_preserves_the_original
    assert preserves?(pristine)
  end

  def test_appended_test_preserves_the_original
    assert preserves?(pristine.sub(/^end\s*\z/, "  def test_extra\n    assert true\n  end\nend\n"))
  end

  def test_whitespace_only_changes_preserve_the_original
    assert preserves?(pristine.gsub(/^ +/) { |indent| " " * (indent.length + 2) })
  end

  def test_changed_assertion_does_not_preserve_the_original
    refute preserves?(pristine.sub(ORIGINAL_ASSERTION, "    assert_equal [], writer.events\n"))
  end

  def test_removed_assertion_does_not_preserve_the_original
    refute preserves?(pristine.sub(ORIGINAL_ASSERTION, ""))
  end

  def test_reordered_original_lines_do_not_preserve_the_original
    refute preserves?(pristine.lines.reverse.join)
  end

  def test_empty_submission_does_not_preserve_the_original
    refute preserves?("")
  end

  # Small self-contained fixture so the copy-based path is exercised without
  # depending on the Rails fixtures.
  def with_value_fixture
    Dir.mktmpdir("fixture-test-run") do |dir|
      fixture = File.join(dir, "fixture")
      FileUtils.mkdir_p(File.join(fixture, "test"))
      File.write(File.join(fixture, "test", "test_value.rb"), <<~RUBY)
        require "minitest/autorun"
        require_relative "../lib/value"

        class ValueTest < Minitest::Test
          def test_answer
            assert_equal 2, Value.answer
          end
        end
      RUBY
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(File.join(workspace, "lib"))
      File.write(File.join(workspace, "lib", "value.rb"), "class Value\n  def self.answer\n    2\n  end\nend\n")
      yield fixture, workspace
    end
  end

  def test_call_reports_an_untouched_workspace_as_preserved
    with_value_fixture do |fixture, workspace|
      FileUtils.mkdir_p(File.join(workspace, "test"))
      FileUtils.cp(File.join(fixture, "test", "test_value.rb"), File.join(workspace, "test", "test_value.rb"))

      result = RubyAgentSkills::FixtureTestRun.call(workspace: workspace, fixture_root: fixture, test_file: "test/test_value.rb")

      assert result.success?, result.output
      refute result.test_modified
      refute result.test_weakened
    end
  end

  def test_call_reports_an_extended_workspace_test_as_modified_but_preserved
    with_value_fixture do |fixture, workspace|
      FileUtils.mkdir_p(File.join(workspace, "test"))
      original = File.read(File.join(fixture, "test", "test_value.rb"))
      File.write(
        File.join(workspace, "test", "test_value.rb"),
        original.sub(/^end\s*\z/, "  def test_extra\n    assert_equal 2, Value.answer\n  end\nend\n")
      )

      result = RubyAgentSkills::FixtureTestRun.call(workspace: workspace, fixture_root: fixture, test_file: "test/test_value.rb")

      assert result.test_modified
      refute result.test_weakened
    end
  end

  # Grading still runs the pristine test, so the functional outcome is correct
  # here; the weakening is reported separately for the tests check to act on.
  def test_call_reports_an_edited_original_assertion_as_weakened
    with_value_fixture do |fixture, workspace|
      FileUtils.mkdir_p(File.join(workspace, "test"))
      File.write(
        File.join(workspace, "test", "test_value.rb"),
        File.read(File.join(fixture, "test", "test_value.rb")).sub("assert_equal 2", "assert true")
      )

      result = RubyAgentSkills::FixtureTestRun.call(workspace: workspace, fixture_root: fixture, test_file: "test/test_value.rb")

      assert result.test_modified
      assert result.test_weakened
      assert result.success?, result.output
    end
  end

  def test_call_reports_a_deleted_workspace_test_as_weakened
    with_value_fixture do |fixture, workspace|
      result = RubyAgentSkills::FixtureTestRun.call(workspace: workspace, fixture_root: fixture, test_file: "test/test_value.rb")

      assert result.test_modified
      assert result.test_weakened
    end
  end

  def grade_active_record_workspace(workspace_test_text)
    Dir.mktmpdir("rails-eval-workspace") do |workspace|
      FileUtils.mkdir_p(File.join(workspace, "lib"))
      FileUtils.mkdir_p(File.join(workspace, "test"))
      FileUtils.cp(REFERENCE_LIB, File.join(workspace, "lib", "solution.rb"))
      File.binwrite(File.join(workspace, TEST_FILE), workspace_test_text)

      Dir.mktmpdir("rails-eval-result") do |result_dir|
        result_file = File.join(result_dir, "result.json")
        env = {
          "RUBY_AGENT_EVAL_ROOT" => ROOT,
          "RUBY_AGENT_EVAL_FILE" => EVAL_FILE,
          "RUBY_AGENT_EVAL_RESULT_FILE" => result_file
        }
        stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, VERIFIER, chdir: workspace)
        result = File.file?(result_file) ? JSON.parse(File.read(result_file, encoding: "UTF-8")) : nil
        [status, result, stdout + stderr]
      end
    end
  end

  def test_verifier_passes_the_reference_with_the_original_test
    status, result, output = grade_active_record_workspace(pristine)

    assert status.success?, output
    assert_equal "pass", result.dig("checks", "tests", "status")
  end

  def test_verifier_fails_the_tests_check_when_an_original_assertion_is_weakened
    weakened = pristine.sub(ORIGINAL_ASSERTION, "    assert true\n")
    status, result, output = grade_active_record_workspace(weakened)

    refute status.success?, output
    assert_equal "fail", result.dig("checks", "tests", "status")
    assert_includes result.dig("checks", "tests", "evidence"), "removes or alters original fixture assertions"
    assert_equal "pass", result.dig("checks", "functional", "status")
  end
end
