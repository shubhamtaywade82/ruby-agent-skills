# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

module RubyAgentSkills
  # Runs a fixture's original test file against an agent's workspace.
  #
  # The workspace copy of the test file is agent-editable, so grading with it
  # lets an agent pass by weakening assertions. This copies the workspace to a
  # scratch directory, restores the fixture's test file at its original
  # relative path (so `require_relative "../lib/..."` still resolves), and
  # runs it there. The agent's own workspace is never modified.
  #
  # Restoring the original test only protects the functional check. The
  # workspace copy still decides whether the agent's own `tests` check passes,
  # so `test_weakened` reports whether that copy dropped or altered any original
  # line. Extending the file is allowed; weakening it is not.
  module FixtureTestRun
    Result = Struct.new(
      :stdout, :stderr, :status, :test_modified, :test_weakened, keyword_init: true
    ) do
      def success?
        status.success?
      end

      def output
        stdout + stderr
      end
    end

    # True when every non-blank line of the pristine test appears in the
    # submitted test, in the same order. Added tests, assertions and setup keep
    # the original contract. Removing, editing or reordering an original line
    # does not. Lines are compared after stripping surrounding whitespace only.
    def self.preserves_pristine?(pristine_text, submitted_text)
      original = pristine_text.each_line.map(&:strip).reject(&:empty?)
      matched = 0
      submitted_text.each_line do |line|
        break if matched == original.length

        matched += 1 if line.strip == original[matched]
      end
      matched == original.length
    end

    def self.call(workspace:, fixture_root:, test_file:)
      pristine = File.join(fixture_root, test_file)
      raise ArgumentError, "fixture test file not found: #{pristine}" unless File.file?(pristine)

      pristine_text = File.binread(pristine)
      submitted = File.join(workspace, test_file)
      submitted_text = File.file?(submitted) ? File.binread(submitted) : nil
      modified = submitted_text.nil? || submitted_text != pristine_text
      weakened = submitted_text.nil? || !preserves_pristine?(pristine_text, submitted_text)

      Dir.mktmpdir("ruby-agent-fixture-test-") do |scratch|
        FileUtils.cp_r(File.join(workspace, "."), scratch)
        target = File.join(scratch, test_file)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(pristine, target)

        stdout, stderr, status = Open3.capture3("ruby", "-Ilib", test_file, chdir: scratch)
        Result.new(
          stdout: stdout, stderr: stderr, status: status,
          test_modified: modified, test_weakened: weakened
        )
      end
    end
  end
end
