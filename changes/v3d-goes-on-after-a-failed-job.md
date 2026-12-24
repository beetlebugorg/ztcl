<!-- area: Platforms -->
- **The V3D of a Raspberry Pi goes on after a job that did not end**: one
  job that hung turned the V3D off until the next start, so an app drew
  slowly from then on. Now the driver stops the job, tests the V3D with
  a small job, and goes on. Three failed jobs within a minute turn it
  off as
  before. The status says how many jobs failed, and the text of the
  last.
