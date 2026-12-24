# frozen_string_literal: true

require "test_helper"
require "json"
require "yaml"

class AgentSkillTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  SKILL = "skills/solid-objects/SKILL.md"
  PLUGIN_MANIFEST = ".claude-plugin/plugin.json"
  MARKETPLACE_MANIFEST = ".claude-plugin/marketplace.json"

  LINK = /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/
  FENCED_CODE = /^[ \t]*```.*?^[ \t]*```[ \t]*$/m
  HEADING = /^ {0,3}\#{1,6}[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$/
  ANCHOR_PUNCTUATION = /[^\p{L}\p{M}\p{N}\p{Pc}\- ]/

  test "the agent skill and Claude plugin manifests exist" do
    [ SKILL, PLUGIN_MANIFEST, MARKETPLACE_MANIFEST ].each do |path|
      assert_path_exists File.join(ROOT, path), "#{path} is missing"
    end
  end

  test "the skill frontmatter names solid-objects and describes when to use it" do
    frontmatter = File.read(File.join(ROOT, SKILL))[/\A---\n(.*?)\n---\n/m, 1]

    refute_nil frontmatter, "#{SKILL} does not start with YAML frontmatter"
    skill = YAML.safe_load(frontmatter)

    assert_equal "solid-objects", skill["name"]
    refute_empty skill["description"].to_s.strip
  end

  test "the skill links only to files and headings that exist" do
    broken_links = relative_links(SKILL).reject { |link| link_resolves?(SKILL, link) }

    assert_empty broken_links, "#{SKILL} links to missing #{broken_links.join(", ")}"
  end

  test "the skill names the core workflow entry points" do
    skill = File.read(File.join(ROOT, SKILL))

    [ "commit_action", "solid_objects start", "context.id" ].each do |term|
      assert_includes skill, term, "#{SKILL} does not mention #{term}"
    end
  end

  test "the plugin manifest parses and matches the gem version" do
    plugin = JSON.parse(File.read(File.join(ROOT, PLUGIN_MANIFEST)))

    assert_equal "solid-objects", plugin["name"]
    assert_equal SolidObjects::VERSION, plugin["version"]
  end

  test "the marketplace manifest lists the plugin from the repository root" do
    marketplace = JSON.parse(File.read(File.join(ROOT, MARKETPLACE_MANIFEST)))
    plugin = marketplace.fetch("plugins").find { |entry| entry["name"] == "solid-objects" }

    refute_nil plugin, "the marketplace lists no solid-objects plugin"
    assert_equal "./", plugin["source"]
  end

  private

  def relative_links(document)
    prose(File.join(ROOT, document)).scan(LINK).flatten.reject do |link|
      link.start_with?("http://", "https://", "mailto:")
    end
  end

  def link_resolves?(document, link)
    path, fragment = link.split("#", 2)
    source = File.join(ROOT, document)
    target = path.empty? ? source : File.expand_path(path, File.dirname(source))
    return false unless File.exist?(target)
    return true if fragment.nil? || File.extname(target) != ".md"

    heading_anchors(target).include?(fragment)
  end

  def heading_anchors(path)
    occurrences = {}

    prose(path).scan(HEADING).flatten.each do |heading|
      base = github_anchor(heading)
      anchor = base

      while occurrences.key?(anchor)
        occurrences[base] += 1
        anchor = "#{base}-#{occurrences[base]}"
      end

      occurrences[anchor] = 0
    end

    occurrences.keys
  end

  def github_anchor(heading)
    heading.delete("`").downcase.gsub(ANCHOR_PUNCTUATION, "").tr(" ", "-")
  end

  def prose(path)
    File.read(path).gsub(FENCED_CODE, "")
  end
end
