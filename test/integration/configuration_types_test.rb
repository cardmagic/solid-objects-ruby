# rbs_inline: enabled

require "test_helper"
require "tmpdir"
require "packaged_type_check"

class ConfigurationTypesTest < ActiveSupport::TestCase
  include PackagedTypeCheck

  test "packaged configuration contract types allow_idle_supervisor as a boolean" do
    Dir.mktmpdir("solid-objects-configuration-types") do |directory|
      project = File.join(directory, "consumer")
      Gem::Package.new(build_package(directory)).extract_files(project)
      FileUtils.cp(root_path("test/types/configuration.rbs"), File.join(project, "sig/consumer.rbs"))
      consumer_path = File.join(project, "consumer.rb")
      consumer = File.read(root_path("test/types/configuration.rb"))
      File.write(consumer_path, consumer)
      File.write(File.join(project, "Steepfile"), <<~RUBY)
        target :consumer do
          signature "sig"
          check "consumer.rb"
          configure_code_diagnostics(Diagnostic::Ruby.strict)
        end
      RUBY

      output, status = typecheck(project)
      assert status.success?, output

      [
        [ "allow_idle_supervisor = true", 'allow_idle_supervisor = "yes"', "Ruby::ArgumentTypeMismatch" ],
        [ "allow_idle_supervisor\n", "allow_idle_supervisor + 1\n", "Ruby::NoMethod" ]
      ].each do |original, invalid, diagnostic|
        File.write(consumer_path, consumer.sub(original, invalid))
        output, status = typecheck(project)
        refute status.success?, "invalid consumer escaped the compiler: #{invalid}"
        assert_includes output, diagnostic
      end
    end
  end
end
