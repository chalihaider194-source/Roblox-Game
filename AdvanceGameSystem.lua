-- Gets the Players service so the script can detect players joining, leaving, and collecting coins.
local Players = game:GetService("Players")
-- Gets DataStoreService so player progress can be saved between game sessions.
local DataStoreService = game:GetService("DataStoreService")

-- Opens this game's saved-data store. Keep this name stable to continue using the same stored data.
local Store = DataStoreService:GetDataStore("CoinSimulator_V1")

-- CONFIGURATION: These values control the main game settings. Change them here instead of searching through the whole script.
-- Game Constants
local COIN_SPAWN_COUNT = 15
local COIN_RESPAWN_DELAY = 3
local SPAWN_AREA_RANGE = 33

local DEFAULT_COINS = 0
local DEFAULT_REBIRTHS = 0
local DEFAULT_MULTIPLIER_LEVEL = 0
local DEFAULT_SPEED_LEVEL = 0

local BASE_SPEED = 16
local SPEED_INCREMENT = 2

local COIN_UPGRADE_COST = 50
local SPEED_UPGRADE_COST = 75
local REBIRTH_REQUIREMENT = 500

local MAX_DATA_RETRIES = 4
local AUTO_SAVE_INTERVAL = 120

-- RUNTIME STATE: These tables keep temporary information for each player while the server is running.
-- State Tables
local playerConnections = {}
local lastCoins = {}
local updatingCoins = {}
local dataLoadedState = {}

--==================================================
-- DATA HELPERS
--==================================================

-- Creates the folders and IntValues needed for a player's coins, rebirths, and upgrade levels.
local function ensurePlayerStats(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then
		leaderstats = Instance.new("Folder")
		leaderstats.Name = "leaderstats"
		leaderstats.Parent = player
	end

-- Reuses an existing IntValue or creates one with the supplied starting value.
	local function ensureIntValue(parent, name, defaultValue)
		local val = parent:FindFirstChild(name)
		if not val then
			val = Instance.new("IntValue")
			val.Name = name
			val.Value = defaultValue
			val.Parent = parent
		end
		return val
	end

-- Creates or retrieves the Coins value shown on the player leaderboard.
	local coins = ensureIntValue(leaderstats, "Coins", DEFAULT_COINS)
-- Creates or retrieves the Rebirths value shown on the player leaderboard.
	local rebirths = ensureIntValue(leaderstats, "Rebirths", DEFAULT_REBIRTHS)

-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not playerData then
		playerData = Instance.new("Folder")
		playerData.Name = "PlayerData"
		playerData.Parent = player
	end

-- Stores how many coin-multiplier upgrades the player has purchased.
	local multiplierLevel = ensureIntValue(playerData, "MultiplierLevel", DEFAULT_MULTIPLIER_LEVEL)
-- Stores how many speed upgrades the player has purchased.
	local speedLevel = ensureIntValue(playerData, "SpeedLevel", DEFAULT_SPEED_LEVEL)

	return coins, rebirths, multiplierLevel, speedLevel
end

-- Calculates the total coin multiplier using rebirth bonuses and purchased multiplier upgrades.
local function getMultiplier(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then
		return 1
	end

	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	if not rebirths or not multiplierLevel then
		return 1
	end

-- Each rebirth adds a permanent +1 multiplier bonus; math.max prevents negative values.
	local permanentBonus = 1 + math.max(0, rebirths.Value)
-- Each multiplier upgrade adds another +1 upgrade bonus.
	local upgradeBonus = 1 + math.max(0, multiplierLevel.Value)

	return permanentBonus * upgradeBonus
end

-- Applies the player's saved speed-upgrade level to their current character.
local function updateSpeed(player)
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not playerData then return end

	local speedLevel = playerData:FindFirstChild("SpeedLevel")
	if not speedLevel then return end

	local character = player.Character
	if not character then return end

-- Finds the Humanoid because its WalkSpeed property controls character movement speed.
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then return end

	humanoid.WalkSpeed = BASE_SPEED + (math.max(0, speedLevel.Value) * SPEED_INCREMENT)
end

--==================================================
-- COIN SYSTEM (WITH RESPAWN)
--==================================================

-- Picks a random X/Z position inside the configured square coin-spawn area.
local function getRandomCoinPosition()
	local x = math.random(-SPAWN_AREA_RANGE, SPAWN_AREA_RANGE)
	local z = math.random(-SPAWN_AREA_RANGE, SPAWN_AREA_RANGE)
	return Vector3.new(x, 3, z)
end

-- Creates one collectible coin at the supplied world position and handles its collection.
local function spawnCoin(position)
-- Creates the platform players will approach to use the shop.
	local part = Instance.new("Part")
-- Gives the coin a clear name that can be identified in Workspace.
	part.Name = "Collect"
-- Makes the coin spherical rather than a rectangular block.
	part.Shape = Enum.PartType.Ball
-- Gives the coin a bright neon appearance.
	part.Material = Enum.Material.Neon
-- Sets the coin's gold color.
	part.Color = Color3.fromRGB(255, 215, 0)
-- Sets the coin's dimensions to 2 studs on each axis.
	part.Size = Vector3.new(2, 2, 2)
-- Places the coin at the random or supplied spawn position.
	part.Position = position
	part.Orientation = Vector3.new(0, 0, 0)
-- Keeps the coin fixed in place so physics does not make it fall.
	part.Anchored = true
-- Allows players to walk through the coin without being blocked.
	part.CanCollide = false
-- Enables the Touched event so the script can detect collection.
	part.CanTouch = true
	part.CastShadow = false
	part.TopSurface = Enum.SurfaceType.Smooth
-- Adds the created coin to the 3D game world so players can see and touch it.
	part.Parent = workspace

-- Prevents the same coin from rewarding more than one touch.
	local collected = false

-- Runs this collection handler whenever a character part touches the coin.
	part.Touched:Connect(function(hit)
		if collected then return end
		if not hit or not hit.Parent then return end

-- Treats the touching part's parent as the possible character model.
		local character = hit.Parent
-- Confirms the touching model is a living Roblox character.
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 then return end

-- Converts the character model into its owning Player object.
		local player = Players:GetPlayerFromCharacter(character)
		if not player then return end

-- Finds the player's leaderboard data before attempting to award coins.
		local leaderstats = player:FindFirstChild("leaderstats")
		local coins = leaderstats and leaderstats:FindFirstChild("Coins")
		if not coins then return end

-- Locks this coin immediately so repeated touch events cannot award duplicate coins.
		collected = true
-- Disables further touch detection while this coin is being removed.
		part.CanTouch = false

		-- Base +1 coin; multiplier bonus is applied cleanly via coins.Changed
-- Awards one base coin. The Coins.Changed listener later applies any multiplier bonus.
		coins.Value += 1

-- Removes the collected coin from the game world.
		part:Destroy()

-- Waits the configured respawn delay before creating a replacement coin.
		task.delay(COIN_RESPAWN_DELAY, function()
			if workspace then
				spawnCoin(getRandomCoinPosition())
			end
		end)
	end)
end

-- Creates the initial set of collectible coins when the server starts.
for _ = 1, COIN_SPAWN_COUNT do
	spawnCoin(getRandomCoinPosition())
end

--==================================================
-- DATASTORE LOAD & SAVE (WITH RETRIES)
--==================================================

-- Loads a player's saved progress from DataStore, retrying if Roblox reports a temporary error.
local function loadData(player)
-- Uses the same unique key as loadData so this player's record is updated.
	local key = "Player_" .. player.UserId
	local success = false
	local result = nil

-- Retries failed save requests instead of giving up after one temporary error.
	for attempt = 1, MAX_DATA_RETRIES do
-- Protects the DataStore request so an error does not crash the whole server script.
		success, result = pcall(function()
-- Retrieves the saved record for this player; nil means they may be a new player.
			return Store:GetAsync(key)
		end)

		if success then
			break
		end

		warn(string.format("DATA LOAD ATTEMPT %d/%d FAILED for %s: %s", attempt, MAX_DATA_RETRIES, player.Name, tostring(result)))
		if attempt < MAX_DATA_RETRIES then
			task.wait(0.8 * attempt)
		end
	end

	if not success then
		warn("DATA LOAD FAILED PERMANENTLY:", player.Name, result)
		return false
	end

-- Makes sure all required values exist before applying loaded data.
	local coins, rebirths, multiplierLevel, speedLevel = ensurePlayerStats(player)

-- Checks that the returned saved record has the expected table format.
	if typeof(result) == "table" then
		coins.Value = math.max(0, math.floor(tonumber(result.Coins) or DEFAULT_COINS))
		rebirths.Value = math.max(0, math.floor(tonumber(result.Rebirths) or DEFAULT_REBIRTHS))
		multiplierLevel.Value = math.max(0, math.floor(tonumber(result.MultiplierLevel) or DEFAULT_MULTIPLIER_LEVEL))
		speedLevel.Value = math.max(0, math.floor(tonumber(result.SpeedLevel) or DEFAULT_SPEED_LEVEL))
	end

-- Records the loaded coin balance so the multiplier listener can calculate future changes correctly.
	lastCoins[player] = coins.Value
-- Marks loading as successful; saving is blocked until this flag becomes true.
	dataLoadedState[player] = true

	print("DATA LOADED:", player.Name)
	return true
end

-- Collects the player's current progress and writes it to the DataStore with retries.
local function saveData(player)
	-- Never overwrite data if initial load failed
-- Prevents default or incomplete values from overwriting a player's real saved data after a load failure.
	if not dataLoadedState[player] then
		warn("SKIPPING SAVE (Data was not loaded safely):", player.Name)
		return false
	end

-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then
		return false
	end

	local coins = leaderstats:FindFirstChild("Coins")
	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	local speedLevel = playerData:FindFirstChild("SpeedLevel")

	if not coins or not rebirths or not multiplierLevel or not speedLevel then
		return false
	end

-- Builds one record containing every player value this script needs to persist.
	local saveTable = {
		Coins = coins.Value,
		Rebirths = rebirths.Value,
		MultiplierLevel = multiplierLevel.Value,
		SpeedLevel = speedLevel.Value,
	}

-- Uses the same unique key as loadData so this player's record is updated.
	local key = "Player_" .. player.UserId
	local success = false
	local err = nil

-- Retries failed save requests instead of giving up after one temporary error.
	for attempt = 1, MAX_DATA_RETRIES do
-- Catches DataStore errors and stores the error result for logging.
		success, err = pcall(function()
-- Writes the collected player values to the DataStore.
			Store:SetAsync(key, saveTable)
		end)

		if success then
			break
		end

		warn(string.format("DATA SAVE ATTEMPT %d/%d FAILED for %s: %s", attempt, MAX_DATA_RETRIES, player.Name, tostring(err)))
		if attempt < MAX_DATA_RETRIES then
			task.wait(0.8 * attempt)
		end
	end

	if not success then
		warn("DATA SAVE FAILED:", player.Name, err)
		return false
	end

	print("DATA SAVED:", player.Name)
	return true
end

--==================================================
-- MULTIPLIER & UPGRADES & REBIRTH
--==================================================

-- Connects to Coins changes and adds bonus coins whenever the balance increases.
local function connectCoinMultiplier(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
	local coins = leaderstats and leaderstats:FindFirstChild("Coins")
	if not coins then return end

-- Records the loaded coin balance so the multiplier listener can calculate future changes correctly.
	lastCoins[player] = coins.Value
	updatingCoins[player] = false

-- Watches the Coins IntValue so coin rewards from this script receive the multiplier.
	local conn = coins.Changed:Connect(function(newValue)
		if updatingCoins[player] then
			lastCoins[player] = newValue
			return
		end

		local previous = lastCoins[player] or 0
-- Calculates how many coins were added since the previous recorded balance.
		local difference = newValue - previous
		lastCoins[player] = newValue

		if difference <= 0 then
			return
		end

-- Reads the player's current combined multiplier before calculating the bonus.
		local multiplier = getMultiplier(player)
		if multiplier > 1 then
			local extraCoins = math.floor(difference * (multiplier - 1))
			if extraCoins > 0 then
-- Temporarily blocks recursive multiplier handling while the bonus is applied.
				updatingCoins[player] = true
-- Adds the calculated bonus coins to the player's balance.
				coins.Value = newValue + extraCoins
				lastCoins[player] = coins.Value
-- Re-enables normal multiplier handling after the bonus update is complete.
				updatingCoins[player] = false
			end
		end
	end)

	table.insert(playerConnections[player], conn)
end

-- Checks the player's balance and purchases one coin-multiplier level if affordable.
local function buyCoinUpgrade(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local level = playerData:FindFirstChild("MultiplierLevel")
	if not coins or not level then return end

-- Makes each next multiplier level more expensive than the previous one.
	local cost = COIN_UPGRADE_COST * (level.Value + 1)
	if coins.Value < cost then
		print("NOT ENOUGH COINS:", player.Name, "Need:", cost)
		return
	end

-- Charges the player the upgrade price.
	coins.Value -= cost
-- Increases the player's multiplier upgrade level by one.
	level.Value += 1
-- Records the loaded coin balance so the multiplier listener can calculate future changes correctly.
	lastCoins[player] = coins.Value

	print(player.Name, "BOUGHT MULTIPLIER:", getMultiplier(player))
end

-- Checks the player's balance and purchases one movement-speed level if affordable.
local function buySpeedUpgrade(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local level = playerData:FindFirstChild("SpeedLevel")
	if not coins or not level then return end

-- Calculates the next speed-upgrade price using the current level.
	local cost = SPEED_UPGRADE_COST * (level.Value + 1)
	if coins.Value < cost then
		print("NOT ENOUGH COINS:", player.Name, "Need:", cost)
		return
	end

-- Charges the player the upgrade price.
	coins.Value -= cost
-- Increases the player's multiplier upgrade level by one.
	level.Value += 1
-- Records the loaded coin balance so the multiplier listener can calculate future changes correctly.
	lastCoins[player] = coins.Value

-- Immediately applies the newly purchased speed level to the player's character.
	updateSpeed(player)
	print("SPEED UPGRADED:", player.Name, "Level:", level.Value)
end

-- Resets selected progress after the player reaches the rebirth coin requirement.
local function rebirthPlayer(player)
-- Checks whether the player already has a leaderboard folder, avoiding duplicate folders.
	local leaderstats = player:FindFirstChild("leaderstats")
-- Finds or creates a private data folder for upgrade levels that do not need to appear on the leaderboard.
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	local speedLevel = playerData:FindFirstChild("SpeedLevel")

	if not coins or not rebirths or not multiplierLevel or not speedLevel then
		return
	end

	if coins.Value < REBIRTH_REQUIREMENT then
		print("NOT ENOUGH COINS FOR REBIRTH:", player.Name)
		return
	end

-- Resets the coin balance as the cost of rebirth.
	coins.Value = 0
-- Adds one rebirth, increasing the player's permanent multiplier bonus.
	rebirths.Value += 1
-- Resets purchased multiplier upgrades as part of rebirth.
	multiplierLevel.Value = 0
-- Resets purchased speed upgrades as part of rebirth.
	speedLevel.Value = 0
	lastCoins[player] = 0

-- Immediately applies the newly purchased speed level to the player's character.
	updateSpeed(player)
	print("REBIRTH COMPLETED:", player.Name, "Rebirths:", rebirths.Value)
end

--==================================================
-- SHOPS & REBIRTH STATION SETUP
--==================================================

-- Creates a physical shop/station part, or reuses an existing matching BasePart.
local function createShopPart(name, position, color)
	local existing = workspace:FindFirstChild(name)
	if existing and existing:IsA("BasePart") then
		return existing
	end

-- Creates the platform players will approach to use the shop.
	local part = Instance.new("Part")
	part.Name = name
	part.Size = Vector3.new(8, 2, 8)
-- Places the coin at the random or supplied spawn position.
	part.Position = position
-- Keeps the coin fixed in place so physics does not make it fall.
	part.Anchored = true
	part.CanCollide = true
-- Gives the coin a bright neon appearance.
	part.Material = Enum.Material.Neon
	part.Color = color
-- Adds the created coin to the 3D game world so players can see and touch it.
	part.Parent = workspace

	return part
end

-- Adds or updates a ProximityPrompt so players can activate a shop nearby.
local function ensurePrompt(part, actionText, objectText)
	local prompt = part:FindFirstChildOfClass("ProximityPrompt")
	if not prompt then
-- Creates the interaction prompt if the part does not already have one.
		prompt = Instance.new("ProximityPrompt")
		prompt.HoldDuration = 0.5
		prompt.MaxActivationDistance = 12
		prompt.RequiresLineOfSight = false
		prompt.Parent = part
	end
	prompt.ActionText = actionText
	prompt.ObjectText = objectText
	return prompt
end

local coinShop = createShopPart("CoinUpgradeShop", Vector3.new(0, 1, 42), Color3.fromRGB(255, 200, 0))
local coinPrompt = ensurePrompt(coinShop, "Buy Upgrade", "Coin Multiplier Shop")
-- Calls the coin-upgrade purchase function when a player activates this prompt.
coinPrompt.Triggered:Connect(function(player)
	buyCoinUpgrade(player)
end)

local speedShop = createShopPart("SpeedUpgradeShop", Vector3.new(12, 1, 42), Color3.fromRGB(0, 170, 255))
local speedPrompt = ensurePrompt(speedShop, "Buy Upgrade", "Speed Shop")
-- Calls the speed-upgrade purchase function when a player activates this prompt.
speedPrompt.Triggered:Connect(function(player)
	buySpeedUpgrade(player)
end)

local rebirthPart = createShopPart("RebirthStation", Vector3.new(-12, 1, 42), Color3.fromRGB(170, 0, 255))
local rebirthPrompt = ensurePrompt(rebirthPart, "Rebirth", "Rebirth Station")
-- Calls the rebirth function when a player activates this prompt.
rebirthPrompt.Triggered:Connect(function(player)
	rebirthPlayer(player)
end)

--==================================================
-- LIFECYCLE & SHUTDOWN SAVING
--==================================================

-- Sets up a joining player: initializes state, loads data, and connects character events.
local function onPlayerAdded(player)
-- Creates a list to track this player's event connections for cleanup later.
	playerConnections[player] = {}
	dataLoadedState[player] = false

	ensurePlayerStats(player)

-- Loads saved progress before allowing this player to use the game systems.
	local loaded = loadData(player)
	if not loaded then
		player:Kick("Your data could not be loaded safely. Please rejoin.")
		return
	end

-- Starts the coin multiplier listener after the saved balance has been loaded.
	connectCoinMultiplier(player)

-- Reapplies saved movement speed whenever the player's character respawns.
	local charConn = player.CharacterAdded:Connect(function()
		task.wait(0.2)
		updateSpeed(player)
	end)
	table.insert(playerConnections[player], charConn)

	if player.Character then
		updateSpeed(player)
	end

	print("PLAYER READY:", player.Name)
end

-- Handles players who were already in the server when this script started.
for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(onPlayerAdded, player)
end

-- Runs the setup function for every player who joins after server startup.
Players.PlayerAdded:Connect(onPlayerAdded)

-- Saves progress and clears temporary state when a player leaves.
Players.PlayerRemoving:Connect(function(player)
	saveData(player)

	if playerConnections[player] then
-- Loops through the player's tracked event connections.
		for _, conn in ipairs(playerConnections[player]) do
-- Disconnects each event listener to prevent unused connections remaining.
			conn:Disconnect()
		end
	end

	playerConnections[player] = nil
	lastCoins[player] = nil
	updatingCoins[player] = nil
	dataLoadedState[player] = nil
end)

-- Runs the repeating autosave loop in a separate task without blocking other game systems.
task.spawn(function()
	while true do
		task.wait(AUTO_SAVE_INTERVAL)
		for _, player in ipairs(Players:GetPlayers()) do
			task.spawn(saveData, player)
		end
	end
end)

-- Runs a final save attempt when Roblox is shutting down the server.
game:BindToClose(function()
-- Takes a list of players still present so their data can be saved.
	local playersList = Players:GetPlayers()
	local remaining = #playersList
	if remaining == 0 then
		return
	end

	local finished = 0
-- Starts a final save task for each remaining player.
	for _, player in ipairs(playersList) do
		task.spawn(function()
-- Saves this player's current progress during server shutdown.
			saveData(player)
			finished += 1
		end)
	end

	local startTime = os.clock()
-- Waits briefly for save tasks to finish, with a 25-second safety limit.
	while finished < remaining and (os.clock() - startTime) < 25 do
		task.wait(0.1)
	end
end)

-- Prints startup messages in the server output so the developer can confirm the systems initialized.
print("====================================")
print("COIN SIMULATOR ADVANCED SYSTEMS ON")
print("COIN SHOP READY")
print("SPEED SHOP READY")
print("REBIRTH SYSTEM READY")
print("DATA SAVING READY")
-- Prints startup messages in the server output so the developer can confirm the systems initialized.
print("====================================")
