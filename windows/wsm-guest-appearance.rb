require 'fiddle'

desired = ARGV.fetch(0, 'read')
abort 'Expected light, dark, or read' unless %w[light dark read].include?(desired)

begin
  skylight = Fiddle.dlopen('/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight')
  boolean = Fiddle::TYPE_CHAR
  getter = Fiddle::Function.new(skylight['SLSGetAppearanceThemeLegacy'], [], boolean)
  read_mode = -> { getter.call.zero? ? 'light' : 'dark' }
  if desired != 'read'
    dark = desired == 'dark' ? 1 : 0
    begin
      notifying = skylight['SLSSetAppearanceThemeNotifying']
      setter = Fiddle::Function.new(notifying, [boolean, boolean], Fiddle::TYPE_VOID)
      setter.call(dark, 1)
    rescue Fiddle::DLError
      setter = Fiddle::Function.new(skylight['SLSSetAppearanceThemeLegacy'], [boolean], Fiddle::TYPE_VOID)
      setter.call(dark)
    end
    20.times do
      break if read_mode.call == desired
      sleep 0.2
    end
    abort 'The guest appearance did not change' unless read_mode.call == desired
  end
  puts read_mode.call
rescue Fiddle::DLError
  abort 'The guest appearance interface is unavailable on this macOS version'
end
