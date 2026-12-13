require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.pattern = "test/**/*_test.rb"
  t.warning = false
end

task default: :test

desc "Run database migrations"
task :migrate do
  ENV["AUTO_MIGRATE"] = "1"
  require_relative "config/boot"
  puts "Migrated #{Cadence::Config.database_url.sub(/:[^:@\/]+@/, ":***@")}"
end

desc "Publish due posts once (for an external cron)"
task :publish do
  require_relative "config/boot"
  p Cadence::Publisher.run
end

desc "Email each opted-in user a digest of the last 24 hours"
task :digest do
  require_relative "config/boot"
  since = Time.now.utc - 86_400
  Cadence::User.where(notify_digest: true).each do |user|
    posts = Cadence::Post.where(user_id: user.id, status: "posted").where { posted_at > since }.order(:posted_at).all
    Cadence::Notifier.digest(user, posts) if posts.any?
  end
end
