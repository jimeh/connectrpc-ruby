# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../scripts/scheduled_alert"

RSpec.describe ScheduledAlert do
  let(:soak) do
    { "id" => 900, "name" => "Lifecycle campaign", "path" => ".github/workflows/soak.yml", "workflow_id" => 55,
      "event" => "schedule", "status" => "completed", "conclusion" => "failure", "run_number" => 12,
      "run_attempt" => 1, "head_sha" => "abc123", "html_url" => "https://github.com/owner/repo/actions/runs/900",
      "repository" => { "html_url" => "https://github.com/owner/repo" } }
  end
  let(:newer) do
    soak.merge("id" => 901, "run_number" => 13, "head_sha" => "def456",
               "html_url" => "https://github.com/owner/repo/actions/runs/901")
  end
  let(:bot) { { "login" => "github-actions[bot]" } }
  let(:issue) do
    { "number" => 7, "html_url" => "https://github.com/owner/repo/issues/7", "body" => "Old report", "user" => bot }
  end

  def decide(trigger = soak, target: trigger, issue: nil, reported: false)
    described_class.decide(trigger, target: target, issue: issue, reported: reported)
  end

  describe ".decide" do
    described_class::FAILING.each do |conclusion|
      it "opens, comments or holds for a newest scheduled run that concluded #{conclusion}" do
        target = soak.merge("conclusion" => conclusion)
        expect(decide(target).to_h).to eq(action: :open, reason: "run #12 attempt 1 #{conclusion} with no open alert")
        expect(decide(target, issue: issue).action).to eq(:comment)
        expect(decide(target, issue: issue, reported: true).to_h)
          .to eq(action: :none, reason: "run #12 attempt 1 #{conclusion} already reported on #7")
      end
    end

    it "closes an open alert when the newest scheduled run succeeded, and does nothing without one" do
      success = soak.merge("conclusion" => "success")
      expect(decide(success, issue: issue).to_h)
        .to eq(action: :close, reason: "run #12 attempt 1 success with open alert #7")
      expect(decide(success).to_h).to eq(action: :none, reason: "run #12 attempt 1 success with no open alert")
    end

    it "applies the newest run's outcome from an older run's handler, whatever that run concluded" do
      older_success = soak.merge("conclusion" => "success")
      expect(decide(older_success, target: newer).to_h)
        .to eq(action: :open, reason: "run #13 attempt 1 failure with no open alert")
      expect(decide(soak, target: newer.merge("conclusion" => "success"), issue: issue).action).to eq(:close)
    end

    it "waits while the newest scheduled run is queued, running or being re-run" do
      %w[queued in_progress].each do |status|
        rerun = newer.merge("status" => status, "conclusion" => nil, "run_attempt" => 2)
        [soak, soak.merge("conclusion" => "success")].each do |trigger|
          expect(decide(trigger, target: rerun, issue: issue).to_h)
            .to eq(action: :none, reason: "run #13 attempt 2 is #{status}")
        end
      end
      expect(decide(soak, target: nil, issue: issue).to_h).to eq(action: :none, reason: "no scheduled run found")
    end

    %w[push pull_request workflow_dispatch].each do |event|
      it "never acts on a #{event} trigger" do
        %w[failure success].each do |conclusion|
          trigger = soak.merge("event" => event)
          expect(decide(trigger, target: soak.merge("conclusion" => conclusion), issue: issue).to_h)
            .to eq(action: :none, reason: "not a scheduled run (#{event})")
        end
      end
    end

    it "does nothing for a workflow it does not watch or a newest run whose conclusion does not alert" do
      expect(decide(soak.merge("path" => ".github/workflows/release.yml"), target: soak).to_h)
        .to eq(action: :none, reason: "not a watched workflow (.github/workflows/release.yml)")
      [nil, "neutral", "skipped", "stale", "action_required"].each do |conclusion|
        expect(decide(soak, target: soak.merge("conclusion" => conclusion), issue: issue).action)
          .to eq(:none), conclusion.inspect
      end
    end
  end

  describe ".report" do
    it "names the run, attempt, conclusion, commit and failed jobs as code spans" do
      jobs = [{ "name" => "Lint", "conclusion" => "success" }, { "name" => "Skip", "conclusion" => "skipped" },
              { "name" => "Specs `x` @someone", "conclusion" => "failure" },
              { "name" => "Soak", "conclusion" => "cancelled" }]
      text = described_class.report(soak, jobs)
      expect(text).to include("https://github.com/owner/repo/actions/runs/900/attempts/1", "Lifecycle campaign",
                              "`failure`", "`abc123`", "- ``Specs `x` @someone`` (failure)", "- `Soak` (cancelled)")
      expect(text).not_to include("Lint", "Skip")
    end

    it "pads a code span whose job name starts or ends with a backtick" do
      jobs = [{ "name" => "`lead", "conclusion" => "failure" }, { "name" => "trail`", "conclusion" => "failure" }]
      expect(described_class.report(soak, jobs)).to include("- `` `lead `` (failure)", "- `` trail` `` (failure)")
    end

    it "tells an attempt without jobs apart from one whose jobs reported no failure" do
      expect(described_class.report(soak, [])).to include("No jobs ran.")
      expect(described_class.report(soak, [{ "name" => "Lint", "conclusion" => "success" }]))
        .to include("No job reported a failure; see the run.")
    end
  end

  describe ".main" do
    let(:fake_api) do
      Class.new do
        attr_reader :reads, :writes
        attr_accessor :trigger, :scheduled, :runs, :issues, :notes

        def initialize
          @reads = []
          @writes = []
          @runs = {}
          @issues = []
          @notes = []
        end

        def scheduled_runs(workflow_id) = (reads << [:scheduled_runs, workflow_id]) && scheduled
        def run(id) = (reads << [:run, id]) && runs.fetch(id)
        def open_issues(title) = (reads << [:open_issues, title]) && issues
        def comments(number) = (reads << [:comments, number]) && notes

        def jobs(run)
          reads << [:jobs, run["id"]]
          [{ "name" => "Lifecycle campaign async / run #{run['run_number']}", "conclusion" => "failure" }]
        end

        def ensure_label = writes << [:label]
        def create_issue(title, body) = (writes << [:create, title, body]) && { "html_url" => "https://x/issues/8" }
        def comment(number, body) = (writes << [:comment, number, body]) && { "html_url" => "https://x/c/1" }
        def close(number, body) = writes << [:close, number, body]
        def close_duplicate(number, of) = writes << [:duplicate, number, of]
      end
    end
    let(:api) do
      fake_api.new.tap do |fake|
        fake.trigger = soak
        fake.scheduled = [soak]
      end
    end
    let(:duplicate) { { "number" => 9, "html_url" => "https://github.com/owner/repo/issues/9" } }
    let(:marker) { "<!-- scheduled-alert run=900 attempt=1 -->" }
    let(:out) { StringIO.new }

    def run(env = {}) = described_class.main(env, out: out, api: api)

    it "ensures the label and opens an issue naming the run, commit and failed jobs, ending with its marker" do
      expect(run.action).to eq(:open)
      expect(api.writes.map(&:first)).to eq(%i[label create])
      _, title, body = api.writes.last
      expect(title).to eq("Scheduled lifecycle campaign failing")
      expect(body).to include("actions/runs/900/attempts/1", "`abc123`", "`Lifecycle campaign async / run 12`",
                              "scheduled-alerts.yml", "https://github.com/owner/repo/blob/HEAD/docs/ci.md#scheduled-run-alerts")
      expect(body).to end_with("\n#{marker}")
      expect(api.reads).to eq([[:scheduled_runs, 55], [:open_issues, title], [:jobs, 900]])
      expect(out.string).to include("open", "https://x/issues/8")
    end

    it "reports the newest run's outcome, read by id, from an older run's handler" do
      api.trigger = soak.merge("conclusion" => "success")
      api.scheduled = [newer.merge("status" => "in_progress", "conclusion" => nil), soak]
      api.runs = { 901 => newer }
      expect(run.action).to eq(:open)
      body = api.writes.last.last
      expect(body).to include("actions/runs/901/attempts/1", "[#13]", "`def456`", "`Lifecycle campaign async / run 13`")
      expect(body).to end_with("<!-- scheduled-alert run=901 attempt=1 -->")
      expect(api.reads).to include([:run, 901])
      expect(api.reads.last).to eq([:jobs, 901])
    end

    it "uses the trigger's own read when the runs list still shows it running" do
      api.scheduled = [soak.merge("status" => "in_progress", "conclusion" => nil),
                       soak.merge("id" => 899, "run_number" => 11)]
      expect(run.action).to eq(:open)
      expect(api.writes.last.last).to include("`failure`")
      expect(api.reads.map(&:first)).not_to include(:run)
    end

    it "closes on the trigger's success when the runs list omits it and shows an older failure" do
      api.trigger = newer.merge("conclusion" => "success")
      api.issues = [issue]
      expect(run.to_h).to eq(action: :close, reason: "run #13 attempt 1 success with open alert #7")
      expect(api.writes.map { |write| write.first(2) }).to eq([[:close, 7]])
      expect(api.writes.last.last).to include("actions/runs/901/attempts/1")
      expect(api.reads.map(&:first)).not_to include(:run)
    end

    it "waits when a newer run that the list shows completed is being re-run" do
      api.issues = [issue]
      api.scheduled = [newer.merge("conclusion" => "success"), soak.merge("id" => 899, "run_number" => 11), soak]
      api.runs = { 901 => newer.merge("status" => "in_progress", "conclusion" => nil, "run_attempt" => 2) }
      expect(run.to_h).to eq(action: :none, reason: "run #13 attempt 2 is in_progress")
      expect(api.reads).to include([:run, 901])
      expect(api.writes).to eq([])
    end

    it "posts one comment ending with its marker on an alert that does not report the run yet" do
      api.issues = [issue]
      api.notes = [{ "body" => "<!-- scheduled-alert run=899 attempt=1 -->" }]
      expect(run.action).to eq(:comment)
      expect(api.writes.map { |write| write.first(2) }).to eq([[:comment, 7]])
      expect(api.writes.last.last).to include("`Lifecycle campaign async / run 12`")
      expect(api.writes.last.last).to end_with("\n#{marker}")
      expect(api.reads).to include([:comments, 7])
    end

    it "only closes duplicates when the alert's body already reports the newest run's attempt" do
      api.issues = [issue.merge("body" => "Report\n\n#{marker}"), duplicate]
      expect(run.to_h).to eq(action: :none, reason: "run #12 attempt 1 failure already reported on #7")
      expect(api.reads).not_to include([:comments, 7])
      expect(api.writes).to eq([[:duplicate, 9, 7]])
      expect(out.string).to include("already reported on #7); closed duplicates #9")
    end

    it "only closes duplicates when a comment already reports the newest run's attempt" do
      api.issues = [issue, duplicate]
      api.notes = [{ "body" => "First", "user" => bot }, { "body" => "Report\n\n#{marker}", "user" => bot }]
      expect(run.to_h).to eq(action: :none, reason: "run #12 attempt 1 failure already reported on #7")
      expect(api.reads).to include([:comments, 7])
      expect(api.writes).to eq([[:duplicate, 9, 7]])
    end

    it "writes nothing when the newest run is already reported and no duplicate is open" do
      api.issues = [issue.merge("body" => marker)]
      expect(run.action).to eq(:none)
      expect(api.writes).to eq([])
      expect(out.string).not_to include("duplicate")
    end

    it "ignores a marker in a comment by anyone but the alert's author" do
      api.issues = [issue]
      api.notes = [{ "body" => marker, "user" => { "login" => "someone" } }, { "body" => marker }]
      expect(run.action).to eq(:comment)
      expect(api.writes.map { |write| write.first(2) }).to eq([[:comment, 7]])
    end

    it "comments again for a newer attempt of a reported run" do
      api.issues = [issue.merge("body" => marker)]
      api.trigger = soak.merge("run_attempt" => 2)
      expect(run.action).to eq(:comment)
      expect(api.writes.last.last).to end_with("<!-- scheduled-alert run=900 attempt=2 -->")
    end

    it "closes the alert with a comment when the newest run succeeded" do
      api.issues = [issue]
      api.trigger = soak.merge("conclusion" => "success")
      expect(run.action).to eq(:close)
      expect(api.writes.map { |write| write.first(2) }).to eq([[:close, 7]])
      expect(api.writes.first.last).to include("succeeded", "`abc123`", "actions/runs/900/attempts/1")
    end

    it "comments on the oldest open alert, then closes each newer one as its duplicate" do
      api.issues = [issue, duplicate]
      expect(run.action).to eq(:comment)
      expect(api.writes.map { |write| write.first(2) }).to eq([[:comment, 7], [:duplicate, 9]])
      expect(api.writes.last).to eq([:duplicate, 9, 7])
      expect(out.string)
        .to include("comment (run #12 attempt 1 failure with open alert #7) https://x/c/1; closed duplicates #9")
    end

    it "closes the oldest alert and each newer duplicate when the newest run succeeded" do
      api.issues = [issue, duplicate]
      api.trigger = soak.merge("conclusion" => "success")
      expect(run.action).to eq(:close)
      expect(api.writes.map { |write| write.first(2) }).to eq([[:close, 7], [:duplicate, 9]])
      expect(api.writes.last).to eq([:duplicate, 9, 7])
    end

    it "only closes duplicates while the newest run is being re-run" do
      api.issues = [issue, duplicate]
      api.trigger = newer.merge("status" => "in_progress", "conclusion" => nil, "run_attempt" => 2)
      expect(run.to_h).to eq(action: :none, reason: "run #13 attempt 2 is in_progress")
      expect(api.writes).to eq([[:duplicate, 9, 7]])
    end

    it "names the duplicates it would close in a dry run of a decision that writes nothing else" do
      api.issues = [issue.merge("body" => marker), duplicate]
      expect(run("ALERT_DRY_RUN" => "1").action).to eq(:none)
      expect(api.writes).to eq([])
      expect(out.string).to include("already reported on #7); would close duplicates #9")
    end

    it "reads nothing more and writes nothing for a non-scheduled run" do
      api.trigger = soak.merge("event" => "workflow_dispatch")
      expect(run.action).to eq(:none)
      expect(api.reads).to eq([])
      expect(api.writes).to eq([])
      expect(out.string).to include("none", "not a scheduled run (workflow_dispatch)")
    end

    it "prints the decision and text in a dry run without writing, and summarizes the decision" do
      Dir.mktmpdir("connectrpc-scheduled-alert-") do |directory|
        summary = File.join(directory, "summary")
        expect(run("ALERT_DRY_RUN" => "1", "GITHUB_STEP_SUMMARY" => summary).action).to eq(:open)
        expect(api.writes).to eq([])
        expect(out.string).to include("dry run", "open", "Scheduled lifecycle campaign failing", "`abc123`")
        expect(File.read(summary)).to include("open")
      end
    end

    it "names the duplicates it would close in a dry run without writing" do
      api.issues = [issue, duplicate]
      expect(run("ALERT_DRY_RUN" => "1").action).to eq(:comment)
      expect(api.writes).to eq([])
      expect(out.string).to include("comment (run #12 attempt 1 failure with open alert #7); would close duplicates #9")
    end
  end

  describe ScheduledAlert::Api do
    let(:env) do
      { "GH_TOKEN" => "token", "GITHUB_REPOSITORY" => "owner/repo", "RUN_ID" => "900" }
    end
    let(:api) { described_class.new(env) }
    let(:repo) { "https://api.github.com/repos/owner/repo" }

    def response(code, body = nil, link = nil)
      Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s).new("1.1", code.to_s, "").tap do |page|
        page.instance_variable_set(:@body, body.nil? ? "" : JSON.generate(body))
        page.instance_variable_set(:@read, true)
        page["link"] = link if link
      end
    end

    # Stubs the HTTP boundary: each request takes the next queued response.
    def serve(*responses)
      requests = []
      api.define_singleton_method(:request) do |method, url, payload = nil|
        requests << [method, url.to_s, payload].compact
        responses.shift or raise "unexpected #{method} #{url}"
      end
      requests
    end

    it "reads the triggering run and any other run by id, as of their latest attempts" do
      requests = serve(response(200, "id" => 900, "run_attempt" => 2), response(200, "id" => 901))
      expect(api.trigger).to include("run_attempt" => 2)
      expect(api.run(901)).to eq("id" => 901)
      expect(requests).to eq([[:get, "#{repo}/actions/runs/900"], [:get, "#{repo}/actions/runs/901"]])
    end

    it "lists the given run's jobs in its latest attempt across pages" do
      second = "https://api.github.com/repositories/1/actions/runs/901/attempts/3/jobs?per_page=100&page=2"
      requests = serve(response(200, { "jobs" => [{ "id" => 1 }] }, "<#{second}>; rel=\"next\""),
                       response(200, "jobs" => [{ "id" => 2 }]))
      expect(api.jobs("id" => 901, "run_attempt" => 3)).to eq([{ "id" => 1 }, { "id" => 2 }])
      expect(requests).to eq([[:get, "#{repo}/actions/runs/901/attempts/3/jobs?per_page=100"], [:get, second]])
    end

    it "lists open alerts with the exact title across pages, oldest first, skipping pull requests" do
      second = "https://api.github.com/repositories/1/issues?labels=ci-alert&state=open&per_page=100&page=2"
      first_page = [{ "number" => 9, "title" => "Scheduled CI run failing" },
                    { "number" => 3, "title" => "Scheduled CI run failing", "pull_request" => {} },
                    { "number" => 4, "title" => "Scheduled CI run failing again" }]
      requests = serve(response(200, first_page, "<#{second}>; rel=\"next\""),
                       response(200, [{ "number" => 5, "title" => "Scheduled CI run failing" }]))
      expect(api.open_issues("Scheduled CI run failing").map { |issue| issue["number"] }).to eq([5, 9])
      expect(requests).to eq([[:get, "#{repo}/issues?labels=ci-alert&state=open&per_page=100"], [:get, second]])
    end

    it "lists an issue's comments across pages" do
      second = "https://api.github.com/repositories/1/issues/7/comments?per_page=100&page=2"
      requests = serve(response(200, [{ "body" => "a" }], "<#{second}>; rel=\"next\""),
                       response(200, [{ "body" => "b" }]))
      expect(api.comments(7)).to eq([{ "body" => "a" }, { "body" => "b" }])
      expect(requests).to eq([[:get, "#{repo}/issues/7/comments?per_page=100"], [:get, second]])
    end

    it "lists the workflow's scheduled runs in any status" do
      runs = [{ "run_number" => 12, "status" => "completed" }, { "run_number" => 14, "status" => "in_progress" }]
      requests = serve(response(200, "workflow_runs" => runs))
      expect(api.scheduled_runs(55)).to eq(runs)
      expect(requests).to eq([[:get, "#{repo}/actions/workflows/55/runs?event=schedule&per_page=20"]])
    end

    it "creates a missing label and accepts one that already exists" do
      requests = serve(response(404), response(201, {}))
      api.ensure_label
      expect(requests.first).to eq([:get, "#{repo}/labels/ci-alert"])
      method, url, payload = requests.last
      expect([method, url]).to eq([:post, "#{repo}/labels"])
      expect(payload).to include("name" => "ci-alert", "description" => "A scheduled workflow run is failing")
      serve(response(404), response(422, "message" => "Validation Failed"))
      expect { api.ensure_label }.not_to raise_error
      requests = serve(response(200, "name" => "ci-alert"))
      api.ensure_label
      expect(requests.size).to eq(1)
    end

    it "creates the labelled issue, comments, and closes with a comment first" do
      requests = serve(response(201, "number" => 8), response(201, "id" => 1), response(201, "id" => 2),
                       response(200, "state" => "closed"))
      expect(api.create_issue("Title", "Body")).to include("number" => 8)
      api.comment(8, "Again")
      api.close(8, "Fixed")
      issue = { "title" => "Title", "body" => "Body", "labels" => ["ci-alert"] }
      expect(requests).to eq([[:post, "#{repo}/issues", issue],
                              [:post, "#{repo}/issues/8/comments", { "body" => "Again" }],
                              [:post, "#{repo}/issues/8/comments", { "body" => "Fixed" }],
                              [:patch, "#{repo}/issues/8", { "state" => "closed", "state_reason" => "completed" }]])
    end

    it "closes a duplicate as a duplicate of the oldest alert, with a linking comment first" do
      requests = serve(response(201, "id" => 3), response(200, "state" => "closed"))
      api.close_duplicate(9, 5)
      expect(requests).to eq([[:post, "#{repo}/issues/9/comments", { "body" => "Duplicate of #5." }],
                              [:patch, "#{repo}/issues/9", { "state" => "closed", "state_reason" => "duplicate" }]])
    end

    it "raises with the status and URL for any other response" do
      serve(response(403, "message" => "Forbidden"))
      expect { api.trigger }.to raise_error(RuntimeError, %r{GitHub API 403 for #{repo}/actions/runs/900\z})
      serve(response(500))
      expect { api.ensure_label }.to raise_error(RuntimeError, /GitHub API 500/)
    end
  end
end

RSpec.describe "Scheduled run alerts workflow" do
  let(:workflows) { File.expand_path("../.github/workflows", __dir__) }
  let(:workflow) { YAML.load_file(File.join(workflows, "scheduled-alerts.yml")) }
  let(:ci) { YAML.load_file(File.join(workflows, "ci.yml")) }
  let(:job) { workflow.fetch("jobs").fetch("alert") }
  let(:triggers) { workflow.fetch("on", workflow[true]) }
  let(:scheduled) do
    Dir[File.join(workflows, "*.yml")].filter_map do |file|
      document = YAML.load_file(file)
      on = document.fetch("on", document[true])
      [".github/workflows/#{File.basename(file)}", document.fetch("name")] if on.is_a?(Hash) && on.key?("schedule")
    end.to_h
  end

  it "watches exactly the workflows that have a schedule trigger" do
    expect(scheduled.size).to be >= 3
    expect(ScheduledAlert::WATCHED.keys).to match_array(scheduled.keys)
    expect(triggers.keys).to eq(["workflow_run"])
    expect(triggers.fetch("workflow_run"))
      .to eq("workflows" => scheduled.values.sort, "branches" => ["main"], "types" => ["completed"])
  end

  it "keeps a dispatch or push from cancelling a watched scheduled run" do
    ScheduledAlert::WATCHED.each_key do |path|
      group = YAML.load_file(File.expand_path("../#{path}", __dir__)).dig("concurrency", "group")
      expect(group).to include("github.event_name"), path
    end
  end

  it "runs only for scheduled completions with exact permissions and per-workflow serialization" do
    expect(workflow.fetch("permissions")).to eq({})
    expect(workflow).not_to include("concurrency")
    expect(workflow.fetch("env")).to eq(ci.fetch("env").slice("MISE_ENV", "MISE_LOCKED"))
    expect(workflow.fetch("jobs").keys).to eq(["alert"])
    expect(job.fetch("if")).to eq("github.event.workflow_run.event == 'schedule'")
    expect(job.fetch("permissions")).to eq("actions" => "read", "contents" => "read", "issues" => "write")
    expect(job.fetch("concurrency"))
      .to eq("group" => "scheduled-alerts-${{ github.event.workflow_run.workflow_id }}", "cancel-in-progress" => false)
    expect(job.fetch("timeout-minutes")).to be_between(1, 15)
  end

  it "reuses the CI result job's pinned actions and passes event fields only through env" do
    actions = ->(steps) { steps.filter_map { |step| step.slice("uses", "with") if step["uses"] } }
    expect(actions.call(job.fetch("steps"))).to eq(actions.call(ci.dig("jobs", "ci_result", "steps")))
    runs = job.fetch("steps").filter_map { |step| step["run"] }
    expect(runs).to eq(["mise run ci:alert"])
    expect(runs.join).not_to include("${{")
    step = job.fetch("steps").find { |entry| entry["run"] }
    expect(step.fetch("env")).to eq("RUN_ID" => "${{ github.event.workflow_run.id }}",
                                    "GH_TOKEN" => "${{ github.token }}")
  end

  it "runs the alert script through its Mise task" do
    output, error, status = Open3.capture3("mise", "tasks", "info", "ci:alert", "--json")
    expect(status.success?).to be(true), error
    expect(JSON.parse(output).fetch("run")).to eq(["ruby scripts/scheduled_alert.rb"])
  end
end
