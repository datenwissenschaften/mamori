Feature: 2.6.0 Mamori agent service and API

  The agent runs scheduled jobs behind an HTTP API on a root-only Unix socket. It refuses a job that cannot run safely,
  keeps every run in a journal, and resumes paused workloads.

  Scenario: A configuration file others can read is refused
    Given a valid configuration file with mode 644
    When the agent loads it
    Then it refuses with "must belong to root with mode 600"

  Scenario: An unknown configuration key is refused
    Given a configuration file with the key "stack_rot"
    When the agent loads it
    Then it refuses with "unknown key stack_rot"

  Scenario: A missing value is refused
    Given a configuration file without "stack_root"
    When the agent loads it
    Then it refuses with "stack_root is required"

  Scenario Outline: A configuration that still names Greenbone is refused with the way out
    Given a configuration file from 2.6.0 with "<key>"
    When the agent loads it
    Then it refuses with "Greenbone was removed in 3.0.0: delete memory_gate_gb and jobs.greenbone"
    And it refuses with "upgrading-to-3.0.0"

    Examples:
      | key            |
      | memory_gate_gb |
      | jobs.greenbone |

  Scenario: The API answers on a socket only root can use
    Given a running agent
    When the client asks for "/v1/health"
    Then the answer is 200
    And the socket has mode 600

  Scenario: A job runs and its run is kept
    Given a running agent with a job "probe" that succeeds
    When the client starts the job "probe" and waits
    Then the answer is 200 with result "ok"
    And the runs list holds one "probe" run with result "ok"
    And the status names the last "probe" run

  Scenario: A failed job fails its timer unit
    Given a running agent with a job "probe" that fails
    When the client starts the job "probe" and waits
    Then the answer is 500 with result "failed"

  Scenario: An unknown job is refused
    Given a running agent
    When the client starts the job "nothing" and waits
    Then the answer is 404

  Scenario: A job refuses an unmounted volume
    Given a running agent whose stack root is not mounted, with a job "probe" that succeeds
    When the client starts the job "probe" and waits
    Then the answer is 503 with result "refused"
    And the job did not run

  Scenario: A scan holds the maintenance lock shared while it runs
    Given a running agent with a job "probe" that checks the lock
    When the client starts the job "probe" and waits
    Then the answer is 200 with result "ok"
    And the job saw the lock held shared

  Scenario: No scan starts during an update
    Given a running agent with a job "probe" that succeeds
    And an update holds the maintenance lock
    When the client starts the job "probe" and waits
    Then the answer is 409 with result "refused"
    And the job did not run

  Scenario: The same job never runs twice at once
    Given a running agent with a job "probe" that waits to be released
    When the client starts the job "probe" without waiting
    And the client starts the job "probe" and waits
    Then the answer is 409
    And the first run ends "ok" once released

  Scenario: Pause hooks run around a job
    Given a running agent with a pause hook "app" and a job "probe" that pauses "app"
    When the client starts the job "probe" and waits
    Then the answer is 200 with result "ok"
    And the hooks ran "ready app, stop app, job, start app"
    And no pause marker is left

  Scenario: A paused workload resumes when the job fails
    Given a running agent with a pause hook "app" and a job "probe" that pauses "app" and fails
    When the client starts the job "probe" and waits
    Then the answer is 500 with result "failed"
    And the hooks ran "ready app, stop app, job, start app"
    And no pause marker is left

  Scenario: A workload that never gets ready is not stopped
    Given a running agent with a pause hook "app" that is never ready, and a job "probe" that pauses "app"
    When the client starts the job "probe" and waits
    Then the answer is 500 with result "failed"
    And the hooks ran "ready app"

  Scenario: A paused workload resumes after a crash
    Given a pause marker for "app" left by a killed run
    When the agent starts
    Then the hooks ran "start app"
    And no pause marker is left
