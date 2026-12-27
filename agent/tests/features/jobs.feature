Feature: 2.6.0 scan jobs

  Each scan writes <stack_root>/reports/<category>/<YYYY-MM-DD>/summary.md and <category>.json with severity counts,
  the layout the evidence collectors read.

  Scenario: Trivy scans every local image from a saved archive
    Given the images "app:1.0, db:2.0" on the host
    When the trivy job runs
    Then each image was saved to the scan folder and scanned with --input, without the Docker socket
    And the trivy report counts 1 high and 1 low per image
    And no image archive is left

  Scenario: An image pulled by digest only is scanned by its digest
    Given the images "app:1.0, pinned@sha256:1111111111111111111111111111111111111111111111111111111111111111" on the host
    When the trivy job runs
    Then each image was saved to the scan folder and scanned with --input, without the Docker socket

  Scenario: An image that fails to scan fails the run, and the others are still reported
    Given the images "app:1.0, broken:1.0" on the host
    And Trivy fails on "broken:1.0"
    When the trivy job runs
    Then the run failed naming "broken:1.0"
    And the trivy report holds "app:1.0"

  Scenario: The network scan runs nmap, then nuclei on the ports nmap found
    Given the scan targets "192.0.2.10, 198.51.100.0/30"
    When the netscan job runs
    Then nmap scanned the targets with the vulners script
    And nuclei ran from its pinned image on "192.0.2.10:22"
    And the nmap report counts 1 critical and the nuclei report counts 1 high
    And the nuclei report holds no extracted results

  Scenario: A peer that checks the public ports is reported, and a failing one does not stop the scan
    Given the scan targets "192.0.2.10"
    And the peers "outside" that answers and "broken" that fails
    When the netscan job runs
    Then the nmap summary lists the public ports checked from "outside"
    And the run says the check from "broken" failed

  Scenario: A missing targets file fails the scan
    Given no scan targets file
    When the netscan job runs
    Then the run failed naming "scan-targets"

  Scenario: Greenbone waits for memory
    Given 3 GB of available memory and a gate of 4 GB
    When the greenbone job runs
    Then the stack was not started
    And the run says "3.0 GB available"

  Scenario: Greenbone pauses workloads around the stack and scans
    Given 8 GB of available memory and a gate of 4 GB
    And the scan targets "192.0.2.10"
    When the greenbone job runs
    Then the order was "stop app, compose up, scan, compose stop, compose down, start app"
    And the stack was stopped with a grace of 300 seconds
    And the greenbone report counts 1 high

  Scenario: The watchdog stops Greenbone when memory runs low
    Given 8 GB of available memory and a gate of 4 GB
    And the scan targets "192.0.2.10"
    And memory falls to 1 GB during the scan
    When the greenbone job runs
    Then the run failed naming "watchdog"
    And the order ends "compose stop, compose down, start app"
