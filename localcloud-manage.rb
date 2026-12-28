#!/usr/bin/env ruby
# Manage the LocalCloud runtime for Cloud Lab.
#
# Usage:
#   localcloud-manage.rb set-version TAG_OR_IMAGE   # pin an image, pull it, apply with rollback
#   localcloud-manage.rb reinstall                  # pull the current image again, recreate container, rollback on failure
#   localcloud-manage.rb upgrade                    # update the CLI, pull the newest image on the channel, rollback on failure
#
# LocalCloud data lives in the localcloud-data Docker volume and is never
# removed here. The selected image is written to host.image in
# ~/.local/share/localcloud/localcloud.yaml.

require 'yaml'
require 'open3'
require 'fileutils'

HOME = Dir.home
ENV['PATH'] = "#{HOME}/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:#{ENV['PATH']}"

CONFIG = File.join(HOME, '.local', 'share', 'localcloud', 'localcloud.yaml')
BACKUP = CONFIG + '.upgrade.bak'
REPO = 'agentcloud/localcloud'
DEFAULT_IMAGE = "#{REPO}:lite"

def run_cmd(*args)
  out, status = Open3.capture2e(*args)
  [out.to_s, status.success?]
end

def container_exists?
  _out, ok = run_cmd('docker', 'inspect', 'localcloud')
  ok
end

def container_image
  out, ok = run_cmd('docker', 'inspect', '-f', '{{.Config.Image}}', 'localcloud')
  ok ? out.strip : ''
end

def container_image_id
  out, ok = run_cmd('docker', 'inspect', '-f', '{{.Image}}', 'localcloud')
  ok ? out.strip : ''
end

def normalize_image(input)
  value = input.to_s.strip
  return nil if value.empty? || value =~ /\s/
  if value.include?('/')
    value = "#{value}:latest" unless value.split('/').last.include?(':')
    value
  elsif value.include?(':')
    value
  else
    "#{REPO}:#{value}"
  end
end

def pull_image(image)
  puts "Pulling #{image}..."
  out, ok = run_cmd('docker', 'pull', image)
  unless ok
    $stderr.puts(out.strip.empty? ? "Could not pull #{image}" : out.strip)
    return false
  end
  true
end

def load_config
  return {} unless File.exist?(CONFIG)
  cfg = YAML.load_file(CONFIG)
  cfg.is_a?(Hash) ? cfg : {}
rescue StandardError
  {}
end

def write_config(cfg)
  FileUtils.mkdir_p(File.dirname(CONFIG))
  tmp = CONFIG + '.cloudlab.tmp'
  File.write(tmp, YAML.dump(cfg))
  File.rename(tmp, CONFIG)
end

def restore_config(previous)
  return unless previous
  tmp = CONFIG + '.restore.tmp'
  File.write(tmp, previous)
  File.rename(tmp, CONFIG)
end

def set_host_image(image)
  cfg = load_config
  host = cfg['host'].is_a?(Hash) ? cfg['host'] : {}
  host['image'] = image
  cfg['host'] = host
  write_config(cfg)
end

def start_localcloud(extra = [])
  run_cmd('localcloud', 'start', '--local-only', '--no-pull', '--tail', '0', *extra)
end

def localcloud_logs
  out, _ok = run_cmd('docker', 'logs', '--tail', '40', 'localcloud')
  out[-3500..-1] || out
end

def previous_refs(image, image_id)
  refs = []
  refs << image unless image.nil? || image.empty?
  refs << image_id unless image_id.nil? || image_id.empty?
  refs.uniq
end

def rollback(refs, previous_config)
  restore_config(previous_config)
  out, ok = start_localcloud
  if ok
    puts 'Rolled back LocalCloud to the previous configuration.'
    return true
  end
  $stderr.puts 'Restoring previous configuration failed; trying previous image directly...'
  refs.each do |ref|
    out2, ok2 = start_localcloud(['--image', ref])
    if ok2
      puts "Rolled back LocalCloud to previous image #{ref}."
      return true
    end
    $stderr.puts out2.strip
  end
  false
end

def apply_version(image, previous_config, refs)
  set_host_image(image)
  out, ok = start_localcloud
  return true if ok

  $stderr.puts "LocalCloud failed to start with #{image}:"
  $stderr.puts out.strip
  logs = localcloud_logs
  $stderr.puts "--- localcloud logs ---\n#{logs}" unless logs.strip.empty?
  rollback(refs, previous_config)
  false
end

def cmd_set_version(input)
  image = normalize_image(input)
  if image.nil?
    $stderr.puts 'A version tag or image reference is required (for example lite, 0.1.20-lite, or 0.1.20).'
    return 2
  end

  previous_config = File.exist?(CONFIG) ? File.read(CONFIG) : nil
  File.write(BACKUP, previous_config) if previous_config
  refs = previous_refs(container_image, container_image_id)

  return 1 unless pull_image(image)

  puts "Applying LocalCloud image #{image}..."
  if apply_version(image, previous_config, refs)
    puts "LocalCloud is now using #{image}."
    return 0
  end
  1
end

def cmd_reinstall
  current = container_image
  if current.nil? || current.empty?
    cfg = load_config
    current = (cfg['host'].is_a?(Hash) && cfg['host']['image']) || DEFAULT_IMAGE
  end

  refs = previous_refs(container_image, container_image_id)
  return 1 unless pull_image(current)

  puts "Reinstalling LocalCloud with #{current}..."
  _out, ok = run_cmd('docker', 'rm', '-f', 'localcloud')
  out, ok = start_localcloud
  if ok
    puts out.strip unless out.strip.empty?
    puts "LocalCloud was reinstalled with #{current}."
    return 0
  end

  $stderr.puts 'LocalCloud reinstall failed:'
  $stderr.puts out.strip
  logs = localcloud_logs
  $stderr.puts "--- localcloud logs ---\n#{logs}" unless logs.strip.empty?
  refs.each do |ref|
    out2, ok2 = start_localcloud(['--image', ref])
    if ok2
      puts "Rolled back LocalCloud to previous image #{ref}."
      break
    end
    $stderr.puts out2.strip
  end
  1
end

def cmd_upgrade
  refs = previous_refs(container_image, container_image_id)

  puts 'Updating the LocalCloud CLI...'
  update_out, update_ok = run_cmd('localcloud', 'update')
  puts update_out.strip unless update_out.strip.empty?
  unless update_ok
    $stderr.puts 'LocalCloud CLI update failed; the runtime was not changed.'
    return 1
  end

  puts 'Checking for a newer LocalCloud image...'
  out, ok = run_cmd('localcloud', 'start', '--pull', '--local-only', '--tail', '0')
  if ok
    puts out.strip unless out.strip.empty?
    puts 'LocalCloud upgrade complete.'
    return 0
  end

  $stderr.puts 'LocalCloud upgrade failed:'
  $stderr.puts out.strip
  logs = localcloud_logs
  $stderr.puts "--- localcloud logs ---\n#{logs}" unless logs.strip.empty?

  refs.each do |ref|
    out2, ok2 = start_localcloud(['--image', ref])
    if ok2
      puts "Rolled back LocalCloud to previous image #{ref}."
      break
    end
    $stderr.puts out2.strip
  end
  1
end

mode = ARGV[0].to_s
case mode
when 'set-version'
  exit cmd_set_version(ARGV[1].to_s)
when 'reinstall'
  exit cmd_reinstall
when 'upgrade'
  exit cmd_upgrade
else
  $stderr.puts 'Usage: localcloud-manage.rb set-version TAG_OR_IMAGE | reinstall | upgrade'
  exit 2
end
