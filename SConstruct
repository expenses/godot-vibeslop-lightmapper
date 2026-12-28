import os

ARGUMENTS.setdefault('target', 'template_release')
ARGUMENTS.setdefault('api_version', '4.7')
ARGUMENTS.setdefault('build_profile', os.path.abspath('profile.json'))
env = SConscript('build/godot-cpp/SConstruct')
env.Append(CXXFLAGS=['-O3'])
lib = env.SharedLibrary('addons/lightmap/bin/lightmap', Glob('src/*.cpp'))
Default(lib)
