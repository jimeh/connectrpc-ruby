# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require_relative "ci_result"

# Opens, comments on or closes one alert issue per scheduled workflow from a
# completed run attempt (RUN_ID, RUN_ATTEMPT). decide is pure; main reads only
# what the decision needs and writes nothing under ALERT_DRY_RUN=1.
module ScheduledAlert # rubocop:disable Metrics/ModuleLength
  LABEL = "ci-alert"
  # Keyed by path so renaming a workflow keeps its issue. The spec ties these
  # keys to every workflow with a schedule trigger.
  WATCHED = {
    ".github/workflows/ci.yml" => "Scheduled CI run failing",
    ".github/workflows/soak.yml" => "Scheduled lifecycle campaign failing",
    ".github/workflows/canary.yml" => "Scheduled pins-lifted canary failing"
  }.freeze
  FAILING = %w[failure timed_out startup_failure cancelled].freeze
  PASSED_JOBS = %w[success skipped neutral].freeze

  Decision = Struct.new(:action, :reason, keyword_init: true) do
    def write? = action != :none
  end

  module_function

  # attempt: the run attempt from the REST API. issue: the open alert or nil.
  # latest_attempt: the run's newest attempt number. newest_completed: the
  # highest run_number among the workflow's completed scheduled runs. Either
  # number may be nil when not yet read, which never supersedes.
  def decide(attempt, issue:, latest_attempt:, newest_completed:)
    skip(attempt) || superseded(attempt, latest_attempt, newest_completed) || act(attempt, issue)
  end

  # The decision for an attempt that can never write, whatever the issue state.
  def skip(attempt)
    event, path, status, conclusion = attempt.values_at("event", "path", "status", "conclusion")
    reason = if event != "schedule" then "not a scheduled run (#{event})"
             elsif !WATCHED.key?(path) then "not a watched workflow (#{path})"
             elsif status != "completed" then "attempt #{attempt['run_attempt']} is #{status}"
             elsif !actionable?(conclusion) then "conclusion #{conclusion || 'none'} does not alert"
             end
    reason && none(reason)
  end

  def actionable?(conclusion) = conclusion == "success" || FAILING.include?(conclusion)

  # A newer attempt of this run, or a newer completed scheduled run, decides
  # instead, so a delayed handler cannot undo what a later one did.
  def superseded(attempt, latest_attempt, newest_completed)
    if latest_attempt.to_i > attempt["run_attempt"].to_i
      none("superseded by attempt #{latest_attempt}")
    elsif newest_completed.to_i > attempt["run_number"].to_i
      none("superseded by run ##{newest_completed}")
    end
  end

  def act(attempt, issue)
    conclusion = attempt["conclusion"]
    if conclusion == "success"
      return none("success with no open alert") unless issue

      Decision.new(action: :close, reason: "success with open alert ##{issue['number']}")
    elsif issue
      Decision.new(action: :comment, reason: "#{conclusion} with open alert ##{issue['number']}")
    else
      Decision.new(action: :open, reason: "#{conclusion} with no open alert")
    end
  end

  def none(reason) = Decision.new(action: :none, reason: reason)

  def title(attempt) = WATCHED.fetch(attempt["path"])

  def attempt_url(attempt)
    "#{attempt['html_url'].to_s.sub(%r{/attempts/\d+\z}, '')}/attempts/#{attempt['run_attempt']}"
  end

  def run_line(attempt, outcome)
    "The scheduled #{attempt['name']} run [##{attempt['run_number']}](#{attempt_url(attempt)}) " \
      "attempt #{attempt['run_attempt']} #{outcome} at commit #{code(attempt['head_sha'])}."
  end

  # Failure text shared by the issue body and later comments.
  def report(attempt, jobs)
    failed = jobs.reject { |job| PASSED_JOBS.include?(job["conclusion"]) }
    details = if jobs.empty? then ["No jobs ran."]
              elsif failed.empty? then ["No job reported a failure; see the run."]
              else ["Failed jobs:", "", *failed.map { |job| job_line(job) }]
              end
    [run_line(attempt, "concluded #{code(attempt['conclusion'])}"), "", *details].join("\n")
  end

  def job_line(job) = "- #{code(job['name'])} (#{job['conclusion'] || job['status']})"

  def issue_body(attempt, jobs)
    docs = "#{attempt.dig('repository', 'html_url')}/blob/HEAD/docs/ci.md#scheduled-run-alerts"
    [report(attempt, jobs), "", "---", "",
     "Managed by `.github/workflows/scheduled-alerts.yml` ([docs](#{docs})). Later failing scheduled runs " \
     "comment here; the next successful scheduled run closes this issue."].join("\n")
  end

  def close_text(attempt) = "#{run_line(attempt, 'succeeded')} Closing."

  # A Markdown code span that holds any text, so job names cannot add markup
  # or mentions.
  def code(text)
    text = text.to_s.gsub(/\s+/, " ")
    fence = "`" * ((text.scan(/`+/).map(&:size).max || 0) + 1)
    pad = text.start_with?("`") || text.end_with?("`") ? " " : ""
    "#{fence}#{pad}#{text}#{pad}#{fence}"
  end

  # Reads the issues and the newer-run facts only when they can change the
  # outcome, so a skipped attempt costs only the attempt read. The issue list
  # can lag a just-created issue, so a racing completion may open a second
  # one: the oldest is the alert and the newer ones are its duplicates. Only a
  # writing decision returns duplicates to close; :none leaves them for the
  # next write.
  def resolve(api, attempt)
    skipped = skip(attempt)
    return [skipped, nil, []] if skipped

    issue, *duplicates = api.open_issues(title(attempt))
    decision = decide(attempt, issue: issue, latest_attempt: nil, newest_completed: nil)
    return [decision, issue, []] unless decision.write?

    decision = decide(attempt, issue: issue, latest_attempt: api.latest_attempt,
                               newest_completed: api.newest_completed(attempt["workflow_id"]))
    [decision, issue, decision.write? ? duplicates : []]
  end

  def text(decision, attempt, api)
    case decision.action
    when :open then issue_body(attempt, api.jobs)
    when :comment then report(attempt, api.jobs)
    when :close then close_text(attempt)
    end
  end

  # Returns the URL of the issue or comment written.
  def apply(api, decision, attempt, issue, body)
    case decision.action
    when :open
      api.ensure_label
      api.create_issue(title(attempt), body).fetch("html_url")
    when :comment then api.comment(issue.fetch("number"), body).fetch("html_url")
    when :close
      api.close(issue.fetch("number"), body)
      issue.fetch("html_url")
    end
  end

  # Reads and writes the REST API for one run attempt.
  class Api
    COLOR = "b60205"

    def initialize(env)
      @token = env.fetch("GH_TOKEN")
      @base = URI(env.fetch("GITHUB_API_URL", "https://api.github.com"))
      @repo = "#{@base}/repos/#{env.fetch('GITHUB_REPOSITORY')}"
      @run = "#{@repo}/actions/runs/#{Integer(env.fetch('RUN_ID'), 10)}"
      @attempt = Integer(env.fetch("RUN_ATTEMPT"), 10)
    end

    def attempt = json(call(:get, "#{@run}/attempts/#{@attempt}"))

    def latest_attempt = json(call(:get, @run)).fetch("run_attempt")

    def jobs = pages("#{@run}/attempts/#{@attempt}/jobs?per_page=100") { |body| body.fetch("jobs") }

    # Open issues with the alert label and this exact title, oldest first.
    def open_issues(title)
      issues = pages("#{@repo}/issues?labels=#{LABEL}&state=open&per_page=100") { |body| body }
      matches = issues.select { |issue| !issue.key?("pull_request") && issue["title"] == title }
      matches.sort_by { |issue| issue["number"] }
    end

    def newest_completed(workflow_id)
      url = "#{@repo}/actions/workflows/#{Integer(workflow_id)}/runs?event=schedule&status=completed&per_page=20"
      json(call(:get, url)).fetch("workflow_runs").map { |run| run["run_number"] }.max
    end

    # Creates the label when it is missing; 422 means another writer won.
    def ensure_label
      return unless call(:get, "#{@repo}/labels/#{LABEL}", allow: [404]).is_a?(Net::HTTPNotFound)

      payload = { "name" => LABEL, "color" => COLOR, "description" => "A scheduled workflow run is failing" }
      call(:post, "#{@repo}/labels", payload, allow: [422])
    end

    def create_issue(title, body)
      json(call(:post, "#{@repo}/issues", { "title" => title, "body" => body, "labels" => [LABEL] }))
    end

    def comment(number, body) = json(call(:post, "#{@repo}/issues/#{Integer(number)}/comments", { "body" => body }))

    def close(number, body)
      comment(number, body)
      call(:patch, "#{@repo}/issues/#{Integer(number)}", { "state" => "closed", "state_reason" => "completed" })
    end

    def close_duplicate(number, of)
      comment(number, "Duplicate of ##{Integer(of)}.")
      call(:patch, "#{@repo}/issues/#{Integer(number)}", { "state" => "closed", "state_reason" => "duplicate" })
    end

    private

    def pages(first)
      url = URI(first)
      items = []
      while url
        response = call(:get, url)
        items.concat(yield(json(response)))
        url = CIResult.next_link(response["link"], @base)
      end
      items
    end

    def call(method, url, payload = nil, allow: [])
      url = URI(url)
      response = request(method, url, payload)
      return response if response.is_a?(Net::HTTPSuccess) || allow.include?(response.code.to_i)

      raise "GitHub API #{response.code} for #{url}"
    end

    def json(response) = JSON.parse(response.body)

    def authorize(request)
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/vnd.github+json"
      request["X-GitHub-Api-Version"] = "2022-11-28"
    end

    def request(method, url, payload = nil)
      request = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(method).new(url)
      authorize(request)
      if payload
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(payload)
      end
      Net::HTTP.start(url.host, url.port, use_ssl: url.scheme == "https", open_timeout: 10, read_timeout: 30) do |http|
        http.request(request)
      end
    end
  end

  def main(env = ENV, out: $stdout, api: Api.new(env))
    attempt = api.attempt
    decision, issue, duplicates = resolve(api, attempt)
    body = text(decision, attempt, api)
    dry = env["ALERT_DRY_RUN"] == "1"
    url = write(api, decision, attempt, body, issue: issue, duplicates: duplicates) unless dry
    line = outcome(decision, url, dry, duplicates)
    out.puts(line, *(["", title(attempt), "", body] if dry && body))
    summarize(env, line)
    decision
  end

  # Applies the decision, then closes each duplicate of its issue. Returns the
  # URL apply returns.
  def write(api, decision, attempt, body, issue:, duplicates:)
    url = apply(api, decision, attempt, issue, body)
    duplicates.each { |duplicate| api.close_duplicate(duplicate.fetch("number"), issue.fetch("number")) }
    url
  end

  def summarize(env, line)
    summary = env["GITHUB_STEP_SUMMARY"]
    File.open(summary, "a") { |file| file.puts(line) } if summary && !summary.empty?
  end

  def outcome(decision, url, dry, duplicates)
    line = "Scheduled run alert#{' (dry run)' if dry}: #{decision.action} (#{decision.reason})#{" #{url}" if url}"
    return line if duplicates.empty?

    numbers = duplicates.map { |duplicate| "##{duplicate['number']}" }.join(", ")
    "#{line}; #{dry ? 'would close' : 'closed'} duplicates #{numbers}"
  end
end

ScheduledAlert.main if $PROGRAM_NAME == __FILE__
