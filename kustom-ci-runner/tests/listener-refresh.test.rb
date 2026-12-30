require "yaml"
require "open3"

ROOT = File.expand_path("../..", __dir__)
out, err, status = Open3.capture3("kubectl", "kustomize", File.join(ROOT, "kustom-ci-runner/listener-refresh"))
abort "kubectl kustomize failed: #{err}" unless status.success?
docs = YAML.load_stream(out).compact

$pass = 0
$fail = 0
def check(name, ok)
  ok ? $pass += 1 : $fail += 1
  puts "#{ok ? 'PASS' : 'FAIL'} #{name}"
end

check("everything lands in arc-systems", docs.all? { |d| d.dig("metadata", "namespace") == "arc-systems" })
check("no cluster-wide RBAC", docs.none? { |d| %w[ClusterRole ClusterRoleBinding].include?(d["kind"]) })

roles = docs.select { |d| d["kind"] == "Role" }
rules = roles.flat_map { |r| r["rules"] || [] }
check("one Role", roles.length == 1)
check("the Role touches only autoscalinglisteners",
      rules.all? { |r| r["apiGroups"] == ["actions.github.com"] && r["resources"] == ["autoscalinglisteners"] })
check("the Role can only get, list and patch", rules.all? { |r| (r["verbs"] - %w[get list patch]).empty? })
check("the Role cannot read secrets", rules.none? { |r| (r["resources"] & %w[secrets *]).any? })

job = docs.find { |d| d["kind"] == "CronJob" }
pod = job && job.dig("spec", "jobTemplate", "spec", "template", "spec")
check("the CronJob runs every 5 minutes without overlapping",
      job && job.dig("spec", "schedule") == "*/5 * * * *" && job.dig("spec", "concurrencyPolicy") == "Forbid")
check("each run has a deadline", job && job.dig("spec", "jobTemplate", "spec", "activeDeadlineSeconds").to_i.positive?)
check("the pod uses the listener-refresh account", pod && pod["serviceAccountName"] == "listener-refresh")
images = (pod ? pod["containers"] : []).map { |c| c["image"] }
check("the image is pinned to a version", !images.empty? && images.all? { |i| i.match?(/:\d+\.\d+\.\d+\z/) })
check("the pod runs as non-root", pod && pod.dig("securityContext", "runAsNonRoot") == true)

puts "passed=#{$pass} failed=#{$fail}"
exit($fail.zero? ? 0 : 1)
