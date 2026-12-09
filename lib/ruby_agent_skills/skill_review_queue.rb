# frozen_string_literal: true

require "digest"
require "time"
require "yaml"

module RubyAgentSkills
  # Deterministic choice of exactly one skill to review per run.
  #
  # Selection never calls a model and never judges skill prose. It uses the
  # registered manifest, a content digest of each skill directory, and a review
  # ledger that records only successful reviews. Ties break on skill id, so the
  # same inputs always select the same unit.
  #
  # Priority:
  #   1. never-reviewed: no ledger entry for the skill;
  #   2. content-changed: the skill's digest differs from the reviewed digest;
  #   3. oldest-review: unchanged since review, earliest lastReviewedAt first.
  class SkillReviewQueue
    class Error < StandardError; end

    PROTOCOL = "skill-review-v1"
    SCHEMA_VERSION = 1
    LEDGER_KEYS = %w[reviewedDigest lastReviewedAt status findings].freeze

    Selection = Struct.new(:skill_id, :reason, :content_digest, keyword_init: true) do
      def to_h
        { "skillId" => skill_id, "reason" => reason, "contentDigest" => content_digest }
      end
    end

    attr_reader :skill_ids

    # Reads registered skills from skill-manifest.yml and digests each skill
    # directory. Retired skill ids are excluded even if they still appear.
    def self.from_repository(root)
      manifest_path = File.join(root, "skill-manifest.yml")
      manifest = YAML.safe_load(File.read(manifest_path, encoding: "UTF-8"), permitted_classes: [], aliases: false)
      registered = Hash(manifest["skills"]).keys.map(&:to_s)
      retired = Hash(manifest["retired_skills"]).keys.map(&:to_s)
      ids = (registered - retired).sort

      digests = ids.to_h do |id|
        directory = File.join(root, "skills", id)
        raise Error, "registered skill #{id} has no SKILL.md" unless File.file?(File.join(directory, "SKILL.md"))

        [id, directory_digest(directory)]
      end
      new(skill_ids: ids, digests: digests)
    end

    # SHA-256 over every file's relative path and bytes, in sorted order. It
    # changes only when the skill's content changes, not when history moves.
    def self.directory_digest(directory)
      raise Error, "skill directory not found: #{directory}" unless Dir.exist?(directory)

      files = Dir.glob(File.join(directory, "**", "*"), File::FNM_DOTMATCH).select { |path| File.file?(path) }.sort
      files.each_with_object(Digest::SHA256.new) do |file, sha|
        sha << file.delete_prefix("#{directory}/") << "\0" << File.binread(file) << "\0"
      end.hexdigest
    end

    def self.empty_ledger
      { "schemaVersion" => SCHEMA_VERSION, "reviewProtocol" => PROTOCOL, "units" => {} }
    end

    # Rejects malformed ledgers before any selection. Returns the ledger.
    def self.validate_ledger!(ledger)
      raise Error, "ledger must be a mapping" unless ledger.is_a?(Hash)
      raise Error, "ledger schemaVersion must be #{SCHEMA_VERSION}" unless ledger["schemaVersion"] == SCHEMA_VERSION
      raise Error, "ledger reviewProtocol must be #{PROTOCOL}" unless ledger["reviewProtocol"] == PROTOCOL
      raise Error, "ledger units must be a mapping" unless ledger["units"].is_a?(Hash)

      ledger["units"].each do |id, unit|
        raise Error, "ledger unit #{id} must be a mapping" unless unit.is_a?(Hash)

        missing = LEDGER_KEYS.reject { |key| unit.key?(key) }
        raise Error, "ledger unit #{id} is missing #{missing.join(", ")}" unless missing.empty?
        raise Error, "ledger unit #{id} status must be reviewed" unless unit["status"] == "reviewed"
        raise Error, "ledger unit #{id} reviewedDigest must be a string" unless unit["reviewedDigest"].is_a?(String)
        raise Error, "ledger unit #{id} findings must be a non-negative integer" unless unit["findings"].is_a?(Integer) && unit["findings"] >= 0

        parse_time!(id, unit["lastReviewedAt"])
      end
      ledger
    end

    def self.parse_time!(id, value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise Error, "ledger unit #{id} lastReviewedAt must be an ISO 8601 timestamp"
    end

    def initialize(skill_ids:, digests:)
      @skill_ids = skill_ids.map(&:to_s).uniq.sort
      @digests = digests.transform_keys(&:to_s)
      raise Error, "no registered skills to review" if @skill_ids.empty?

      missing = @skill_ids.reject { |id| @digests.key?(id) }
      raise Error, "no content digest for: #{missing.join(", ")}" unless missing.empty?
    end

    # Chooses exactly one unit. Ledger entries for ids that are no longer
    # registered are ignored.
    def select(ledger = self.class.empty_ledger)
      units = self.class.validate_ledger!(ledger)["units"]

      never = []
      changed = []
      unchanged = []
      @skill_ids.each do |id|
        unit = units[id]
        if unit.nil?
          never << id
        elsif unit["reviewedDigest"] != @digests.fetch(id)
          changed << [self.class.parse_time!(id, unit["lastReviewedAt"]), id]
        else
          unchanged << [self.class.parse_time!(id, unit["lastReviewedAt"]), id]
        end
      end

      if never.any?
        build(never.first, "never-reviewed")
      elsif changed.any?
        build(changed.min.last, "content-changed")
      else
        build(unchanged.min.last, "oldest-review")
      end
    end

    # Selects a specific registered skill, for a manually dispatched review.
    def explicit(skill_id)
      id = skill_id.to_s
      raise Error, "#{id} is not a registered skill" unless @skill_ids.include?(id)

      build(id, "requested")
    end

    # Returns a new ledger with the skill recorded as reviewed against its
    # current digest. The input ledger is not modified. Call this only after
    # the review result has passed verification.
    def record_review(ledger, skill_id, reviewed_at:, findings:)
      id = skill_id.to_s
      raise Error, "#{id} is not a registered skill" unless @skill_ids.include?(id)
      raise Error, "findings must be a non-negative integer" unless findings.is_a?(Integer) && findings >= 0
      raise Error, "reviewed_at must be a Time" unless reviewed_at.is_a?(Time)

      updated = Marshal.load(Marshal.dump(self.class.validate_ledger!(ledger)))
      updated["units"][id] = {
        "reviewedDigest" => @digests.fetch(id),
        "lastReviewedAt" => reviewed_at.utc.iso8601,
        "status" => "reviewed",
        "findings" => findings
      }
      updated
    end

    private

    def build(skill_id, reason)
      Selection.new(skill_id: skill_id, reason: reason, content_digest: @digests.fetch(skill_id))
    end
  end
end
