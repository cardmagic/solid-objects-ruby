# frozen_string_literal: true
# rbs_inline: enabled

module AgentGuideTestHelper
  AGENT_GUIDE = File.expand_path("../docs/agents.md", __dir__)

  # @rbs () -> String
  def agent_guide_verify_step
    File.read(AGENT_GUIDE)[/^## 9\. Verify the implementation\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 9. Verify the implementation section")
  end

  # @rbs (Integer) -> String
  def agent_guide_check(number)
    agent_guide_verify_step[/^#{number}\. (.*?)(?=^#{number + 1}\. )/m, 1] || flunk("docs/agents.md step 9 has no check #{number}")
  end

  # @rbs (String) -> String
  def ruby_block(markdown)
    code = markdown[/^ *```ruby\n(.*?)^ *```$/m, 1] || flunk("no Ruby block in:\n#{markdown}")
    indentation = code[/\A */]
    code.gsub(/^#{indentation}/, "")
  end
end
