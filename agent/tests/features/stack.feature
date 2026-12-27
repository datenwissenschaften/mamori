Feature: 2.6.0 stack installers: pins, data folders and adopt

  install.sh writes compose.mamori.yaml next to the upstream base: every image pinned by digest, pulled only when
  missing, and on a fresh install every named volume bound into the stack folder on the encrypted volume.

  Scenario: A fresh install pins every image and keeps the data on the volume
    Given a base with the services "app, worker" and the named volume "data"
    And pins for "app, worker"
    When the overlay is written for a fresh install
    Then every service runs its pinned image with pull_policy "missing"
    And the volume "data" is bound to the folder "data/data" in the stack folder, which exists

  Scenario: A service without a pin stops the install
    Given a base with the services "app, worker" and the named volume "data"
    And pins for "app"
    When the overlay is written for a fresh install
    Then it fails naming "worker"

  Scenario: Adopt pins what runs and leaves the volumes alone
    Given a base with the services "app, worker" and the named volume "data"
    And pins for "app, worker"
    When the overlay is written for an adopted install
    Then every service runs its pinned image with pull_policy "missing"
    And no volume is redefined

  Scenario: The same configuration under pins is no difference
    Given an old configuration and a new one that differ only in image digests and pull policy
    When they are compared
    Then there is no difference

  Scenario: A difference is named by its path, never by its value
    Given an old configuration with the environment value "SECRET=hunter2" that the new one lacks
    When they are compared
    Then the difference "services.app.environment.SECRET" is named
    And "hunter2" is not printed
