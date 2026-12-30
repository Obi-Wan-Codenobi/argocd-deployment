require "yaml"

ALLOWED_KINDS = %w[Application AppProject].freeze
problems = []

files = Dir.glob("**/apps/*.{yaml,yml}").sort
files.each do |file|
  docs = YAML.load_stream(File.read(file)).compact
  if docs.length != 1
    problems << "#{file}: holds #{docs.length} documents, expected exactly 1"
    next
  end
  doc = docs.first
  kind = doc["kind"]
  meta = doc["metadata"] || {}
  problems << "#{file}: kind #{kind.inspect} is not one of #{ALLOWED_KINDS.join(', ')}" unless ALLOWED_KINDS.include?(kind)
  problems << "#{file}: must live in a kustom-*/apps/ folder" unless file.match?(%r{\Akustom-[^/]+/apps/[^/]+\z})
  problems << "#{file}: metadata.namespace must be argocd" unless meta["namespace"] == "argocd"
  if kind == "AppProject" && !file.start_with?("kustom-argocd/apps/")
    problems << "#{file}: AppProjects belong in kustom-argocd/apps/"
  end
  if kind == "Application" && doc.dig("spec", "project") == "apps-root" && meta["name"] != "root"
    problems << "#{file}: only the root app may use project apps-root"
  end
  next unless kind == "Application"

  if (meta["finalizers"] || []).any? { |f| f.start_with?("resources-finalizer.argocd.argoproj.io") }
    problems << "#{file}: must not set the resources finalizer, or the root app pruning it would delete its workloads"
  end
  sync = doc.dig("spec", "syncPolicy") || {}
  if meta["name"] == "argocd"
    problems << "#{file}: the argocd app must stay manual (no syncPolicy.automated)" if sync.key?("automated")
  elsif sync.key?("automated")
    retry_policy = sync["retry"] || {}
    limit = retry_policy["limit"]
    problems << "#{file}: automated apps must retry forever (syncPolicy.retry.limit: -1)" unless limit.is_a?(Integer) && limit.negative?
    problems << "#{file}: automated apps must set syncPolicy.retry.backoff.maxDuration" unless retry_policy.dig("backoff", "maxDuration")
  end
end

puts "checked #{files.length} files"
if problems.empty?
  puts "ok"
else
  puts problems
  exit 1
end
