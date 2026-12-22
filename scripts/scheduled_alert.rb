# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require_relative "ci_result"

# Opens, comments on or closes one alert issue per scheduled workflow. A
# completed run (RUN_ID) only selects the workflow: the issue is reconciled
# with that workflow's newest scheduled run, so a delayed, dropped or re-run
# completion cannot leave the issue behind newer evidence.
# decide is pure; main reads only what the decision needs and writes nothing
# under ALERT_DRY_RUN=1.
module ScheduledAlert # rubocop:disable Metrics/ModuleLength
  LABEL = "ci-alert"
  # Keyed by path so renaming a workflow keeps its issue. The spec ties these
  # keys to every workflow with a schedule trigger.
  WATCHED = {
    ".github/workflows/ci.yml" => "Scheduled CI run failing",
    ".github/workflows/soak.yml" => "Scheduled lifecycle campaign failing",
    ".github/workflows/fuzz.yml" => "Scheduled fuzz campaign failing",
    ".github/workflows/canary.yml" => "Scheduled pins-lifted canary failing",
    ".github/workflows/canary-newest.yml" => "Scheduled newest-releases canary failing"
  }.freeze
  FAILING = %w[failure timed_out startup_failure cancelled].freeze
  PASSED_JOBS = %w[success skipped neutral].freeze

  Decision = Struct.new(:action, :reason, keyword_init: true)

  module_function

  # trigger: the run whose completion started this handler. target: the
  # workflow's newest scheduled run (its latest attempt) or nil. issue: the
  # open alert or nil. reported: whether the issue already reports the
  # target's run and attempt.
  def decide(trigger, target:, issue:, reported:)
    skip(trigger) || pending(target) || act(target, issue, reported)
  end

  # The decision for a trigger that can never write, whatever the run state.
  def skip(trigger)
    event, path = trigger.values_at("event", "path")
    if event != "schedule" then none("not a scheduled run (#{event})")
    elsif !WATCHED.key?(path) then none("not a watched workflow (#{path})")
    end
  end

  # A newest run that is queued, running or being re-run decides when its own
  # attempt completes.
  def pending(target)
    return none("no scheduled run found") unless target

    none("#{label(target)} is #{target['status']}") unless target["status"] == "completed"
  end

  def act(target, issue, reported)
    conclusion = target["conclusion"]
    run = "#{label(target)} #{conclusion || 'without a conclusion'}"
    return recovered(run, issue) if conclusion == "success"
    return none("#{run} does not alert") unless FAILING.include?(conclusion)
    return Decision.new(action: :open, reason: "#{run} with no open alert") unless issue
    return none("#{run} already reported on ##{issue['number']}") if reported

    Decision.new(action: :comment, reason: "#{run} with open alert ##{issue['number']}")
  end

  def recovered(run, issue)
    return none("#{run} with no open alert") unless issue

    Decision.new(action: :close, reason: "#{run} with open alert ##{issue['number']}")
  end

  def none(reason) = Decision.new(action: :none, reason: reason)

  def label(run) = "run ##{run['run_number']} attempt #{run['run_attempt']}"

  def title(trigger) = WATCHED.fetch(trigger["path"])

  # Ends every issue body and failure comment, so a later handler can tell
  # that this run attempt was already reported.
  def marker(run) = "<!-- scheduled-alert run=#{Integer(run['id'])} attempt=#{Integer(run['run_attempt'])} -->"

  def attempt_url(run)
    "#{run['html_url'].to_s.sub(%r{/attempts/\d+\z}, '')}/attempts/#{run['run_attempt']}"
  end

  def run_line(run, outcome)
    "The scheduled #{run['name']} run [##{run['run_number']}](#{attempt_url(run)}) " \
      "attempt #{run['run_attempt']} #{outcome} at commit #{code(run['head_sha'])}."
  end

  # Failure text shared by the issue body and later comments.
  def report(run, jobs)
    failed = jobs.reject { |job| PASSED_JOBS.include?(job["conclusion"]) }
    details = if jobs.empty? then ["No jobs ran."]
              elsif failed.empty? then ["No job reported a failure; see the run."]
              else ["Failed jobs:", "", *failed.map { |job| job_line(job) }]
              end
    [run_line(run, "concluded #{code(run['conclusion'])}"), "", *details].join("\n")
  end

  def job_line(job) = "- #{code(job['name'])} (#{job['conclusion'] || job['status']})"

  def comment_body(run, jobs) = [report(run, jobs), "", marker(run)].join("\n")

  def issue_body(run, jobs)
    docs = "#{run.dig('repository', 'html_url')}/blob/HEAD/docs/ci.md#scheduled-run-alerts"
    [report(run, jobs), "", "---", "",
     "Managed by `.github/workflows/scheduled-alerts.yml` ([docs](#{docs})). Later failing scheduled runs " \
     "comment here; the next successful scheduled run closes this issue.", "", marker(run)].join("\n")
  end

  def close_text(run) = "#{run_line(run, 'succeeded')} Closing."

  # A Markdown code span that holds any text, so job names cannot add markup
  # or mentions.
  def code(text)
    text = text.to_s.gsub(/\s+/, " ")
    fence = "`" * ((text.scan(/`+/).map(&:size).max || 0) + 1)
    pad = text.start_with?("`") || text.end_with?("`") ? " " : ""
    "#{fence}#{pad}#{text}#{pad}#{fence}"
  end

  # Reads the newest scheduled run and the open issues only for a watched
  # scheduled trigger, and the issue's comments only when the decision would
  # otherwise comment. Returns the decision, the target run, the issue and the
  # duplicates to close. The issue list can lag a just-created issue, so a
  # racing completion may open a second one: the oldest is the alert and the
  # newer ones are its duplicates, closed whatever the decision.
  def resolve(api, trigger)
    skipped = skip(trigger)
    return [skipped, nil, nil, []] if skipped

    target = newest(api, trigger)
    issue, *duplicates = api.open_issues(title(trigger))
    decision = decide(trigger, target: target, issue: issue, reported: reported?([issue&.dig("body")], target))
    decision = recheck(api, trigger, target, issue) if decision.action == :comment
    [decision, target, issue, duplicates]
  end

  # The scheduled run with the highest run number, read by id. The runs list
  # can lag: it may omit the trigger or show an older state of any run, so the
  # trigger's own read replaces its entry and any other newest run is re-read.
  def newest(api, trigger)
    runs = api.scheduled_runs(trigger["workflow_id"]).reject { |run| run["id"] == trigger["id"] }
    candidate = [trigger, *runs].max_by { |run| run["run_number"] }
    candidate.equal?(trigger) ? trigger : api.run(candidate.fetch("id"))
  end

  # A comment is due only when no earlier comment reports the target already.
  # Only the alert's author writes markers; anyone else's copy does not count.
  def recheck(api, trigger, target, issue)
    author = issue.dig("user", "login")
    notes = api.comments(issue.fetch("number")).filter_map do |comment|
      comment["body"] if comment.dig("user", "login") == author
    end
    decide(trigger, target: target, issue: issue, reported: reported?(notes, target))
  end

  def reported?(texts, target) = !target.nil? && texts.any? { |text| text.to_s.include?(marker(target)) }

  def text(decision, run, api)
    case decision.action
    when :open then issue_body(run, api.jobs(run))
    when :comment then comment_body(run, api.jobs(run))
    when :close then close_text(run)
    end
  end

  # Returns the URL of the issue or comment written.
  def apply(api, decision, trigger, issue, body)
    case decision.action
    when :open
      api.ensure_label
      api.create_issue(title(trigger), body).fetch("html_url")
    when :comment then api.comment(issue.fetch("number"), body).fetch("html_url")
    when :close
      api.close(issue.fetch("number"), body)
      issue.fetch("html_url")
    end
  end

  # Reads and writes the REST API for one triggering run.
  class Api
    COLOR = "b60205"

    def initialize(env)
      @token = env.fetch("GH_TOKEN")
      @base = URI(env.fetch("GITHUB_API_URL", "https://api.github.com"))
      @repo = "#{@base}/repos/#{env.fetch('GITHUB_REPOSITORY')}"
      @trigger = Integer(env.fetch("RUN_ID"), 10)
    end

    def trigger = run(@trigger)

    # A run as of its latest attempt.
    def run(id) = json(call(:get, "#{@repo}/actions/runs/#{Integer(id)}"))

    # The given run's jobs in its latest attempt. A re-run of failed jobs
    # lists the jobs it did not repeat under the new attempt too.
    def jobs(run)
      url = "#{@repo}/actions/runs/#{Integer(run['id'])}/attempts/#{Integer(run['run_attempt'])}/jobs?per_page=100"
      pages(url) { |body| body.fetch("jobs") }
    end

    # Open issues with the alert label and this exact title, oldest first.
    def open_issues(title)
      issues = pages("#{@repo}/issues?labels=#{LABEL}&state=open&per_page=100") { |body| body }
      matches = issues.select { |issue| !issue.key?("pull_request") && issue["title"] == title }
      matches.sort_by { |issue| issue["number"] }
    end

    def comments(number) = pages("#{@repo}/issues/#{Integer(number)}/comments?per_page=100") { |body| body }

    # The workflow's most recent scheduled runs in any status, in no
    # guaranteed order.
    def scheduled_runs(workflow_id)
      url = "#{@repo}/actions/workflows/#{Integer(workflow_id)}/runs?event=schedule&per_page=20"
      json(call(:get, url)).fetch("workflow_runs")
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
    trigger = api.trigger
    decision, target, issue, duplicates = resolve(api, trigger)
    body = text(decision, target, api)
    dry = env["ALERT_DRY_RUN"] == "1"
    url = write(api, decision, trigger, body, issue: issue, duplicates: duplicates) unless dry
    line = outcome(decision, url, dry, duplicates)
    out.puts(line, *(["", title(trigger), "", body] if dry && body))
    summarize(env, line)
    decision
  end

  # Applies the decision, then closes each duplicate of its issue. Returns the
  # URL apply returns.
  def write(api, decision, trigger, body, issue:, duplicates:)
    url = apply(api, decision, trigger, issue, body)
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
