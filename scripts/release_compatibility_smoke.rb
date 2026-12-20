# frozen_string_literal: true

# Copied by release_compatibility.rb to a directory outside the checkout, where
# only the installed archives can be loaded.
package, name, version, script = ARGV.shift(4)
gem package
dependency = Gem.loaded_specs[name]
unless dependency&.version.to_s == version
  abort "#{package} activated #{name} #{dependency&.version.inspect}, expected #{version}"
end
load File.expand_path(script)
installed = "#{dependency.full_gem_path}/"
abort "#{name} is not the installed archive: #{installed}" unless installed.start_with?("#{ENV.fetch('GEM_HOME')}/")
if $LOADED_FEATURES.none? { |feature| feature.start_with?("#{installed}lib/") }
  abort "#{package} activated #{name} #{version} but loaded none of its code"
end
load File.expand_path("proof.rb")
