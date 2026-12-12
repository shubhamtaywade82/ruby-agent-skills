# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/ruby_agent_skills/rails_app_eval"

# The Rails application lane. The policy, registry and patch checks run everywhere. The booted reference
# lane needs the fixture gems, so it runs only when RAILS_APP_EVAL_BOOT=1 is set.
class RailsAppEvalSystemTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  EVALUATOR = RubyAgentSkills::RailsAppEval.new(root: File.join(ROOT, "benchmarks", "rails-app"))
  NEW_SERVICE = <<~PATCH
    diff --git a/app/services/task_csv_export.rb b/app/services/task_csv_export.rb
    new file mode 100644
    --- /dev/null
    +++ b/app/services/task_csv_export.rb
    @@ -0,0 +1 @@
    +class TaskCsvExport; end
  PATCH
  ACCEPTANCE_EDIT = <<~PATCH
    diff --git a/test/acceptance/t1_acceptance_test.rb b/test/acceptance/t1_acceptance_test.rb
    --- a/test/acceptance/t1_acceptance_test.rb
    +++ b/test/acceptance/t1_acceptance_test.rb
    @@ -1 +1 @@
    -x
    +y
  PATCH
  ESCAPING = <<~PATCH
    diff --git a/../outside.rb b/../outside.rb
    new file mode 100644
    --- /dev/null
    +++ b/../outside.rb
    @@ -0,0 +1 @@
    +x
  PATCH

  def ticket(id)
    EVALUATOR.tickets.find { |candidate| candidate.id == id } || flunk("ticket #{id} is not registered")
  end

  def test_fixture_is_a_bootable_rails_application
    fixture = EVALUATOR.fixture_root
    assert File.file?(File.join(fixture, "config", "application.rb"))
    assert_match(/gem "rails"/, File.read(File.join(fixture, "Gemfile")))
    refute File.exist?(File.join(fixture, "config", "master.key")), "the fixture must not ship a secret key"
  end

  def test_four_tickets_are_registered_with_their_files
    assert_equal %w[T1 T2 T3 T4], EVALUATOR.tickets.map(&:id)
    EVALUATOR.tickets.each do |ticket|
      assert File.file?(ticket.acceptance_test), "#{ticket.id} acceptance test is missing"
      assert File.file?(ticket.reference_patch), "#{ticket.id} reference patch is missing"
      refute ticket.reserved_paths.empty?, "#{ticket.id} reserves no paths"
    end
    assert_equal ["app/services/"], ticket("T4").forbidden_new_paths
    assert ticket("T4").mutant_patch, "T4 must carry the mutant that the policy has to refuse"
  end

  def test_every_reference_patch_applies_to_the_untouched_fixture
    EVALUATOR.tickets.each do |ticket|
      Dir.mktmpdir do |dir|
        FileUtils.cp_r(File.join(EVALUATOR.fixture_root, "."), dir)
        output, status = Open3.capture2e("git", "apply", "--check", ticket.reference_patch, chdir: dir)
        assert status.success?, "#{ticket.id} reference patch does not apply: #{output}"
      end
    end
  end

  def test_policy_refuses_a_new_service_object_for_t4
    reasons = EVALUATOR.policy_reasons(ticket("T4"), NEW_SERVICE)
    assert(reasons.any? { |reason| reason.include?("app/services/") }, reasons.inspect)
  end

  def test_policy_refuses_changes_to_the_acceptance_test
    reasons = EVALUATOR.policy_reasons(ticket("T1"), ACCEPTANCE_EDIT)
    assert(reasons.any? { |reason| reason.include?("reserved") }, reasons.inspect)
  end

  def test_policy_refuses_paths_that_escape_the_fixture
    reasons = EVALUATOR.policy_reasons(ticket("T1"), ESCAPING)
    assert(reasons.any? { |reason| reason.include?("not relative") }, reasons.inspect)
  end

  def test_policy_refuses_an_empty_patch
    assert_equal ["patch is empty"], EVALUATOR.policy_reasons(ticket("T1"), "  \n")
  end

  def test_reference_patches_pass_the_policy
    EVALUATOR.tickets.each do |ticket|
      reasons = EVALUATOR.policy_reasons(ticket, File.read(ticket.reference_patch))
      assert_empty reasons, "#{ticket.id}: #{reasons.inspect}"
    end
  end

  def test_booted_reference_lane_meets_every_expectation
    skip "set RAILS_APP_EVAL_BOOT=1 to boot the Rails fixture" unless ENV["RAILS_APP_EVAL_BOOT"] == "1"

    report = EVALUATOR.reference_lane
    failed = report.reject { |entry| entry[:passed] }
    assert_empty failed, failed.inspect
  end
end
