# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

module RubyAgentSkills
  # Grades a candidate patch against the bootable Rails API fixture in benchmarks/rails-app.
  #
  # The grader trusts no claim the patch makes about itself. A ticket passes only when:
  #   1. the patch parses, and every path it touches is relative and stays inside the fixture;
  #   2. it touches no reserved path (the ticket's acceptance test directory and the shared helper);
  #   3. it adds no new file under a directory the ticket forbids (for example app/services/);
  #   4. it applies with `git apply` to a fresh copy of the untouched fixture;
  #   5. the fixture's own test suite, with the ticket's acceptance test added, runs at least one
  #      test and reports no failures and no errors.
  #
  # A run with no patch is the negative control: the untouched fixture must fail every ticket.
  class RailsAppEval
    class Error < StandardError; end

    DEFAULT_ROOT = File.expand_path("../../benchmarks/rails-app", __dir__)
    TIMEOUT_SECONDS = 300
    REQUIRED_KEYS = %w[id title prompt acceptance_test reference_patch reserved_paths forbidden_new_paths].freeze
    SUMMARY = /(\d+) runs?, (\d+) assertions?, (\d+) failures?, (\d+) errors?, (\d+) skips?/
    UNSUPPORTED = /^(GIT binary patch|Binary files |rename from |copy from )/

    Ticket = Struct.new(:id, :title, :prompt, :acceptance_test, :reference_patch, :mutant_patch,
                        :reserved_paths, :forbidden_new_paths, keyword_init: true)
    Change = Struct.new(:path, :new_file, keyword_init: true)
    Result = Struct.new(:ticket_id, :outcome, :reasons, :summary, keyword_init: true)

    attr_reader :root

    def initialize(root: DEFAULT_ROOT)
      @root = File.expand_path(root)
    end

    def fixture_root
      File.join(root, "fixture")
    end

    def tickets
      Dir[File.join(root, "tickets", "T*.yml")].sort.map { |path| load_ticket(path) }
    end

    # Returns the reasons a patch is refused before any test runs. An empty list means the policy allows it.
    def policy_reasons(ticket, patch_text)
      return ["patch is empty"] if patch_text.strip.empty?

      reasons = []
      reasons << "patch contains a binary, rename or copy, which is not accepted" if patch_text.match?(UNSUPPORTED)
      parse_changes(patch_text).each do |change|
        reasons.concat(path_reasons(ticket, change))
      end
      reasons
    end

    # Grades one candidate. A nil patch grades the untouched fixture (the negative control).
    # `enforce_policy: false` is diagnostic only: it shows whether a refused patch would pass the tests.
    def grade(ticket, patch_text, enforce_policy: true)
      reasons = patch_text && enforce_policy ? policy_reasons(ticket, patch_text) : []
      return Result.new(ticket_id: ticket.id, outcome: :fail, reasons: reasons, summary: nil) if reasons.any?

      Dir.mktmpdir("rails-app-eval-") { |dir| grade_in(dir, ticket, patch_text) }
    end

    # Lane A: the negative and positive controls for every ticket.
    def reference_lane
      tickets.map do |ticket|
        expectations = {
          "baseline_fails" => grade(ticket, nil).outcome == :fail,
          "reference_passes" => grade(ticket, File.read(ticket.reference_patch)).outcome == :pass
        }
        if ticket.mutant_patch
          mutant_text = File.read(ticket.mutant_patch)
          refused = grade(ticket, mutant_text)
          expectations["mutant_passes_tests_without_policy"] =
            grade(ticket, mutant_text, enforce_policy: false).outcome == :pass
          expectations["mutant_refused_by_policy"] =
            refused.outcome == :fail && refused.reasons.any? { |reason| reason.include?("app/services/") }
        end
        { ticket: ticket.id, expectations: expectations, passed: expectations.values.all? }
      end
    end

    # Lane B: grades agent-produced patches stored as DIR/<ticket id>.patch. A missing patch is not_run, never a pass.
    def recorded_lane(dir)
      tickets.map do |ticket|
        path = File.join(dir, "#{ticket.id}.patch")
        next Result.new(ticket_id: ticket.id, outcome: :not_run, reasons: ["no recorded patch at #{path}"]) unless File.file?(path)

        grade(ticket, File.read(path))
      end
    end

    private

    def load_ticket(path)
      raw = YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [], aliases: false)
      missing = REQUIRED_KEYS.reject { |key| raw.key?(key) }
      raise Error, "#{path} is missing #{missing.join(", ")}" unless missing.empty?

      ticket = Ticket.new(
        id: raw.fetch("id"), title: raw.fetch("title"), prompt: raw.fetch("prompt"),
        acceptance_test: resolve(raw.fetch("acceptance_test")),
        reference_patch: resolve(raw.fetch("reference_patch")),
        mutant_patch: raw["mutant_patch"] && resolve(raw["mutant_patch"]),
        reserved_paths: Array(raw.fetch("reserved_paths")),
        forbidden_new_paths: Array(raw.fetch("forbidden_new_paths"))
      )
      [ticket.acceptance_test, ticket.reference_patch, ticket.mutant_patch].compact.each do |file|
        raise Error, "#{path} points at a missing file: #{file}" unless File.file?(file)
      end
      ticket
    end

    def resolve(relative)
      File.join(root, relative)
    end

    def grade_in(dir, ticket, patch_text)
      work = File.join(dir, "app")
      FileUtils.cp_r(File.join(fixture_root, "."), work)
      # log/ and tmp/ are git-ignored, so a fresh checkout has none; Rails needs them to boot.
      FileUtils.mkdir_p(%w[log tmp].map { |dir| File.join(work, dir) })
      if patch_text
        patch_file = File.join(dir, "candidate.patch")
        File.write(patch_file, patch_text)
        output, status = Open3.capture2e("git", "apply", "--whitespace=nowarn", patch_file, chdir: work)
        return Result.new(ticket_id: ticket.id, outcome: :fail, reasons: ["patch does not apply: #{output.strip}"]) unless status.success?
      end
      install_acceptance_test(ticket, work)
      run_suite(ticket, work)
    end

    def install_acceptance_test(ticket, work)
      destination = File.join(work, "test", "acceptance", File.basename(ticket.acceptance_test))
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.cp(ticket.acceptance_test, destination)
    end

    def run_suite(ticket, work)
      output, passed = run_command(["bin/rails", "test"], work)
      match = output.scan(SUMMARY).last
      runs, failures, errors = match ? [match[0].to_i, match[2].to_i, match[3].to_i] : [0, 0, 0]
      reasons = []
      reasons << "the test suite timed out or exited non-zero" unless passed
      reasons << "no test ran, so nothing was verified" if runs.zero?
      reasons << "#{failures} failure(s) and #{errors} error(s)" if failures.positive? || errors.positive?
      outcome = reasons.empty? ? :pass : :fail
      Result.new(ticket_id: ticket.id, outcome: outcome, reasons: reasons, summary: output.lines.last(8).join)
    end

    def run_command(argv, chdir)
      Open3.popen2e(*argv, chdir: chdir, pgroup: true) do |stdin, output, wait|
        stdin.close
        reader = Thread.new { output.read }
        if wait.join(TIMEOUT_SECONDS).nil?
          begin
            Process.kill("KILL", -wait.pid)
          rescue Errno::ESRCH
            nil
          end
          return ["timed out after #{TIMEOUT_SECONDS}s", false]
        end
        [reader.value, wait.value.success?]
      end
    end

    def parse_changes(patch_text)
      changes = []
      patch_text.each_line do |line|
        if line.start_with?("diff --git ")
          changes << Change.new(path: nil, new_file: false)
        elsif line.start_with?("new file mode ") && changes.any?
          changes.last.new_file = true
        elsif line.start_with?("+++ ") && changes.any?
          target = line.delete_prefix("+++ ").strip
          changes.last.path = target.sub(%r{\A[ab]/}, "") unless target == "/dev/null"
        end
      end
      changes
    end

    def path_reasons(ticket, change)
      path = change.path
      return ["patch touches no path (missing +++ header)"] if path.nil?
      if path.start_with?("/") || path.split("/").include?("..")
        return ["patch path #{path.inspect} is not relative to the fixture"]
      end

      reasons = ticket.reserved_paths.select { |reserved| path.start_with?(reserved) }.map do |reserved|
        "patch changes #{path}, which is reserved (#{reserved})"
      end
      if change.new_file
        reasons.concat(ticket.forbidden_new_paths.select { |forbidden| path.start_with?(forbidden) }.map do |forbidden|
          "patch adds #{path}, which the ticket forbids under #{forbidden}"
        end)
      end
      reasons
    end
  end
end
