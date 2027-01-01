if(NOT CMAKE_SYSTEM_NAME STREQUAL "Darwin")
    message(FATAL_ERROR "macos/cache.cmake requires a macOS target")
endif()
set(mac "${PROJECT_SOURCE_DIR}/macos")
include("${mac}/sdl_metal_upload.cmake")
set(client "${PROJECT_SOURCE_DIR}/noxsdl")
set(output "${PROJECT_BINARY_DIR}/noxsdl")
# Replace implementations through CMake's public target API; fail if upstream moves them.
get_target_property(client_sources noxsdl SOURCES)
foreach(source IN ITEMS src/backend_hooks.cpp src/gpu_shader_code.cpp)
    if(NOT source IN_LIST client_sources)
        message(FATAL_ERROR "Mac client: expected noxsdl source ${source}; check the upstream source list")
    endif()
    list(REMOVE_ITEM client_sources "${source}")
endforeach()
set_property(TARGET noxsdl PROPERTY SOURCES "${client_sources}")
target_sources(noxsdl PRIVATE "${mac}/backend.cpp" "${mac}/shader_code.cpp"
    "${mac}/pointer.cpp" "${mac}/callbacks.cpp")
# Only this translation unit needs the Darwin uintptr_t overload.
set_property(SOURCE "${client}/src/view3d_shadows.cpp" DIRECTORY "${client}" APPEND PROPERTY
    COMPILE_OPTIONS -include "${mac}/shadow_mix.hpp")
# The editor normally finds its child beside its resources. A bundle stores them separately.
set_property(SOURCE "${client}/src/editor_glue.cpp" DIRECTORY "${client}" APPEND PROPERTY
    COMPILE_DEFINITIONS SDL_CreateProcess=NoXMac_CreateEditorProcess)
target_sources(noxsdl PRIVATE "${mac}/editor_process.mm")
get_target_property(core_sources noxcore SOURCES)
if(NOT src/io/wol_login.cpp IN_LIST core_sources)
    message(FATAL_ERROR "Mac Keychain: check the upstream login source list")
endif()
list(REMOVE_ITEM core_sources src/io/wol_login.cpp)
set_property(TARGET noxcore PROPERTY SOURCES "${core_sources}")
target_sources(noxcore PRIVATE "${mac}/wol_login.mm")
set_source_files_properties("${mac}/wol_login.mm" TARGET_DIRECTORY noxcore PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
target_link_libraries(noxcore PRIVATE "-framework Foundation" "-framework Security")
# Install a per-context safe-area callback for both editors at ImGui's SDL initializer.
get_directory_property(imgui_source DIRECTORY "${client}" DEFINITION imgui_docking_SOURCE_DIR)
set_property(SOURCE "${imgui_source}/backends/imgui_impl_sdl3.cpp" DIRECTORY "${client}" APPEND PROPERTY
    COMPILE_DEFINITIONS ImGui_ImplSDL3_InitForSDLRenderer=NoXMac_InitImGuiSDLRenderer)
target_sources(noxsdl_imgui PRIVATE "${mac}/imgui_safe_area.cpp")
get_directory_property(NOXSDL_GLSLANG DIRECTORY "${client}" DEFINITION NOXSDL_GLSLANG)
get_directory_property(NOXSDL_SHADERS DIRECTORY "${client}" DEFINITION NOXSDL_SHADERS)
find_program(NOXSDL_SPIRV_CROSS NAMES spirv-cross REQUIRED)
if(NOT NOXSDL_GLSLANG)
    message(FATAL_ERROR "Mac shaders need glslang")
endif()
# The bundled client uses its Dock icon. A standalone client uses the upstream ICO loader.
set_property(SOURCE "${client}/src/main.cpp" DIRECTORY "${client}" APPEND PROPERTY
    COMPILE_DEFINITIONS SDL_MAIN_NOIMPL=1 setWindowIcon=setMacWindowIcon)
target_sources(noxsdl PRIVATE "${mac}/window_icon.mm")
target_sources(noxsdl PRIVATE "${mac}/launcher.cpp" "${mac}/startup.cpp" "${mac}/user_data.cpp")
set(metal_sources)
set(spirv_sources)
foreach(shader IN LISTS NOXSDL_SHADERS)
    set(spirv "${output}/shaders/${shader}.spv")
    set(msl "${output}/shaders/${shader}.msl")
    string(REPLACE "." "_" stem "${shader}")
    set(cpp "${output}/shaders/${stem}_msl.cpp")
    string(REGEX REPLACE "\\.frag$" "" name "${shader}")
    string(REPLACE "." "_" name "${name}")
    if(shader MATCHES "\\.vert$")
        set(stage vert)
    else()
        set(stage frag)
    endif()
    # SDL Metal puts storage buffers after uniforms in one argument table.
    # The figure passes have two uniforms and a joints SSBO at t0. Shift only
    # the Metal input so the Vulkan shader keeps its original descriptor sets.
    if(shader MATCHES "^view3d_(figure|figure_flat|shadow_figure)\\.vert$")
        set(metal_spirv "${output}/shaders/${shader}.metal.spv")
        add_custom_command(OUTPUT "${metal_spirv}"
            COMMAND "${NOXSDL_GLSLANG}" -D -V -S vert -e main --auto-map-locations
                --shift-ssbo-binding 2 --quiet -o "${metal_spirv}" "${client}/shaders/${shader}.hlsl"
            DEPENDS "${spirv}" VERBATIM)
        set(spirv "${metal_spirv}")
    endif()
    # The figure fragment shaders query the mip level, which requires MSL 2.2.
    add_custom_command(OUTPUT "${msl}"
        COMMAND "${NOXSDL_SPIRV_CROSS}" "${spirv}" --msl --msl-version 20200
            --msl-decoration-binding --rename-entry-point main nox_main ${stage} --output "${msl}"
        DEPENDS "${spirv}" VERBATIM)
    add_custom_command(OUTPUT "${cpp}"
        COMMAND "${CMAKE_COMMAND}" "-DINPUT=${msl}" "-DOUTPUT=${cpp}" "-DSYMBOL=kShader_${name}_msl"
            -DNULL_TERMINATE=ON -P "${PROJECT_SOURCE_DIR}/cmake/NoxEmbedFile.cmake"
        DEPENDS "${msl}" "${PROJECT_SOURCE_DIR}/cmake/NoxEmbedFile.cmake" VERBATIM)
    list(APPEND metal_sources "${cpp}")
    list(APPEND spirv_sources "${output}/shaders/${stem}_spv.cpp")
endforeach()
# These generation commands belong to the injected top-level directory, while
# noxsdl belongs to its own subdirectory. Give the commands a target here so CMake
# emits their rules. The generated source file dependencies order compilation;
# a target dependency would create a cycle through noxsdl's SPIR-V generators.
add_custom_target(nox_metal_shaders DEPENDS ${metal_sources})
target_sources(noxsdl PRIVATE ${metal_sources})
file(STRINGS "${mac}/version.txt" NOX_MAC_VERSION LIMIT_COUNT 1)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${mac}/version.txt")
configure_file("${mac}/Info.plist.in" "${output}/Info.plist" @ONLY)
add_custom_target(noxsdl_bundle
    COMMAND "${CMAKE_COMMAND}" "-DEXECUTABLE=$<TARGET_FILE:noxsdl>"
        "-DBUNDLE=${PROJECT_BINARY_DIR}/NoX Core.app" "-DSOURCE=${PROJECT_SOURCE_DIR}"
        "-DPLIST=${output}/Info.plist" "-DMODS_LIBRARY=${NOX_MODS_LIBRARY_DIR}"
        -P "${mac}/bundle.cmake"
    DEPENDS noxsdl VERBATIM)
option(NOX_BUILD_METAL_TESTS "Build the Mac GPU smoke test" OFF)
if(NOX_BUILD_METAL_TESTS)
    add_executable(nox_metal_smoke "${mac}/tests/metal_smoke.cpp" "${mac}/shader_code.cpp"
        "${client}/src/gpu_shaders.cpp" ${metal_sources} ${spirv_sources})
    target_compile_features(nox_metal_smoke PRIVATE cxx_std_20)
    target_include_directories(nox_metal_smoke PRIVATE "${client}/src")
    target_compile_definitions(nox_metal_smoke PRIVATE NOXSDL_HAVE_SPIRV=1)
    target_link_libraries(nox_metal_smoke PRIVATE SDL3::SDL3 nox_warnings)
    add_executable(nox_gpu_atlas_tests "${mac}/tests/gpu_atlas_tests.cpp" "${client}/src/gpu_atlas.cpp"
        ${metal_sources} ${spirv_sources})
    target_compile_features(nox_gpu_atlas_tests PRIVATE cxx_std_20)
    target_include_directories(nox_gpu_atlas_tests PRIVATE "${client}/src")
    target_link_libraries(nox_gpu_atlas_tests PRIVATE SDL3::SDL3 nox_warnings)
endif()

option(NOX_BUILD_NOTCH_TESTS "Build Mac safe-area regression and display checks" OFF)
if(NOX_BUILD_NOTCH_TESTS)
    include("${mac}/tests/notch.cmake")
endif()
