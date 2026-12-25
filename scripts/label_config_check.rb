#!/usr/bin/env ruby
# frozen_string_literal: true

# Validate the label definitions (.github/labels.yml, the source of truth) and
# that every default label of an issue form (.github/ISSUE_TEMPLATE/*.yml)
# exists there: GitHub silently drops a form label it does not know.
#
#     ruby scripts/label_config_check.rb

require 'set'
require 'yaml'

ROOT = File.expand_path('..', __dir__)
LABELS_FILE = File.join(ROOT, '.github/labels.yml')
TEMPLATE_GLOB = File.join(ROOT, '.github/ISSUE_TEMPLATE/*.yml')

GROUPS = %w[engine platform component type status].freeze

@errors = []

def error(message)
  @errors << message
end

def rel(path)
  path.sub("#{ROOT}/", '')
end

# --- .github/labels.yml ----------------------------------------------------

definitions = YAML.safe_load_file(LABELS_FILE)
error("#{rel(LABELS_FILE)}: expected a list of entries") unless definitions.is_a?(Array)
definitions = [] unless definitions.is_a?(Array)

names = []
definitions.each_with_index do |label, i|
  where = "#{rel(LABELS_FILE)} entry #{i + 1}"
  unless label.is_a?(Hash)
    error("#{where}: expected a mapping, got #{label.class}")
    next
  end

  name = label['name']
  error("#{where}: missing a name") if name.to_s.empty?
  error("#{where} (#{name}): duplicate name") if names.include?(name)
  names << name

  color = label['color'].to_s
  error("#{where} (#{name}): color #{color.inspect} is not six hex digits") unless color.match?(/\A[0-9a-f]{6}\z/)

  error("#{where} (#{name}): missing a description") if label['description'].to_s.empty?

  next unless name.to_s.include?(':')

  group = name.split(':', 2).first
  error("#{where} (#{name}): unknown group #{group.inspect}, expected one of #{GROUPS.join(', ')}") unless
    GROUPS.include?(group)
end

known = names.to_set

# --- issue forms ----------------------------------------------------------

templates = Dir[TEMPLATE_GLOB].reject { |path| File.basename(path) == 'config.yml' }.sort
error("no issue forms found under #{rel(File.dirname(TEMPLATE_GLOB))}") if templates.empty?

templates.each do |path|
  form = YAML.safe_load_file(path)
  Array(form['labels']).each do |label|
    error("#{rel(path)}: default label #{label.inspect} is not in #{rel(LABELS_FILE)}") unless known.include?(label)
  end
end

# --- report ----------------------------------------------------------------

if @errors.empty?
  puts "label config OK: #{names.size} labels, #{templates.size} issue forms"
  exit 0
end

@errors.each { |message| warn "error: #{message}" }
exit 1
