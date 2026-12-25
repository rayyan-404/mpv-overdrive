local anime4k = "~~/shaders/Anime4K_Restore_CNN_M.glsl:~~/shaders/Anime4K_Upscale_CNN_x2_M.glsl"
local artcnn = "~~/shaders/ArtCNN_C4F32.glsl"
local cinema = "~~/shaders/SSimSuperRes.glsl:~~/shaders/KrigBilateral.glsl"

local function set_shaders(value, message)
    mp.set_property("glsl-shaders", value)
    mp.osd_message(message, 1.2)
end

function cycle_anime_shaders()
    local current = mp.get_property("glsl-shaders")
    if current == anime4k then
        set_shaders(artcnn, "󰙴  ArtCNN [Shader Activated]")
    elseif current == artcnn then
        set_shaders("", "󰅖  Shaders Off")
    else
        set_shaders(anime4k, "󰁨  Anime4K [Shader Activated]")
    end
end

function cycle_cinema_shaders()
    local current = mp.get_property("glsl-shaders")
    if current == cinema then
        set_shaders("", "󰅖  Shaders Off")
    else
        set_shaders(cinema, "󰿎  Cinema Clean · SSim + Krig [Shader Activated]")
    end
end

mp.add_key_binding(nil, "cycle-anime-shaders", cycle_anime_shaders)
mp.add_key_binding(nil, "cycle-cinema-shaders", cycle_cinema_shaders)
