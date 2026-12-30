require "yaml"
require "open3"

ROOT = File.expand_path("../..", __dir__)

def render(dir)
  out, err, status = Open3.capture3("kubectl", "kustomize", File.join(ROOT, dir))
  abort "kubectl kustomize #{dir} failed: #{err}" unless status.success?
  YAML.load_stream(out).compact
end

$pass = 0
$fail = 0
def check(name, ok)
  if ok
    $pass += 1
    puts "PASS #{name}"
  else
    $fail += 1
    puts "FAIL #{name}"
  end
end

db = render("kustom-databases/server")
policies = db.select { |d| d["kind"] == "NetworkPolicy" }
deny = policies.find { |p| p.dig("metadata", "name") == "default-deny-ingress" }
check("databases has a default deny ingress policy",
      deny && deny.dig("spec", "podSelector") == {} && deny.dig("spec", "policyTypes") == ["Ingress"] && deny.dig("spec", "ingress").nil?)

allow = policies.find { |p| p.dig("metadata", "name") == "postgres-allow-clients" }
rules = allow ? allow.dig("spec", "ingress") : []
check("postgres has exactly one ingress rule", rules.length == 1)
rule = rules.first || {}
check("that rule opens only TCP 5432", rule["ports"] == [{ "protocol" => "TCP", "port" => 5432 }])

expected_peers = [
  { "namespaceSelector" => { "matchLabels" => { "kubernetes.io/metadata.name" => "prod" } },
    "podSelector" => { "matchLabels" => { "app" => "portfolio-website" } } },
  { "namespaceSelector" => { "matchLabels" => { "kubernetes.io/metadata.name" => "trading-back-testing" } },
    "podSelector" => { "matchLabels" => { "postgres-client" => "trading-back-testing" } } },
  { "podSelector" => { "matchExpressions" => [{ "key" => "app", "operator" => "In", "values" => %w[postgres-setup postgres-backup] }] } }
]
check("only portfolio pods, labelled trading-back-testing pods and the setup and backup jobs may connect", rule["from"] == expected_peers)
check("no other policy in databases allows ingress", (policies - [deny, allow]).empty?)

sts = db.find { |d| d["kind"] == "StatefulSet" && d.dig("metadata", "name") == "postgres" }
check("the policy selects the postgres pods", sts && sts.dig("spec", "template", "metadata", "labels", "app") == "postgres")
backups_on = YAML.load_file(File.join(ROOT, "kustom-databases/server/kustomization.yaml"))["resources"].include?("backup.yaml")
puts "SKIP postgres-backup label check: backup.yaml is commented out" unless backups_on
(backups_on ? %w[postgres-setup postgres-backup] : %w[postgres-setup]).each do |label|
  pod_labels = db.flat_map do |d|
    [d.dig("spec", "template", "metadata", "labels"), d.dig("spec", "jobTemplate", "spec", "template", "metadata", "labels")]
  end.compact
  check("a #{label} job carries the label the policy allows", pod_labels.any? { |l| l["app"] == label })
end

images = db.flat_map do |d|
  spec = d.dig("spec", "template", "spec") || d.dig("spec", "jobTemplate", "spec", "template", "spec") || {}
  (spec["containers"] || []).map { |c| c["image"] }
end
check("every postgres image is pinned to a patch version", !images.empty? && images.all? { |i| i.match?(/\Apostgres:\d+\.\d+-alpine\d+\.\d+\z/) })

prod = render("kustom-portfolio-website/overlays/prod")
web = prod.find { |d| d["kind"] == "Deployment" && d.dig("metadata", "name") == "portfolio-website" }
check("the portfolio pods carry app=portfolio-website", web && web.dig("spec", "template", "metadata", "labels", "app") == "portfolio-website")
check("the old portfolio-db is gone from prod", prod.none? { |d| d.dig("metadata", "name") == "portfolio-db" })

trading = render("kustom-trading-back-testing/config")
trading_policy = trading.find { |d| d["kind"] == "NetworkPolicy" }
check("trading-back-testing allows ingress only from itself, kube-system and the tunnel",
      trading_policy && trading_policy.dig("spec", "ingress") == prod.find { |d| d["kind"] == "NetworkPolicy" }.dig("spec", "ingress"))

puts
puts "passed=#{$pass} failed=#{$fail}"
exit($fail.zero? ? 0 : 1)
