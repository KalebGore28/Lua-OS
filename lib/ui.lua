local ui = {}

local control = function()
    local control = {
        properties = {
            -- Boolean properties
            AllowDrop = false,
            Anchor = false,
            AutoSize = false, -- changeable
            CanFocus = false,
            Enabled = true, -- changeable
            Focused = false, -- changeable
            HasChildren = false,
            TabStop = false,
            Visible = true, -- changeable

            -- Other properties
            BackColor = {0, 0, 0, 255}, -- changeable
            ForeColor = {255, 255, 255, 255}, -- changeable
            Events = {},
            Size = {
                Length = 0,
                Width = 0
            },
            MaximumSize = {
                Length = 0,
                Width = 0
            },
            MinimumSize = {
                Length = 0,
                Width = 0
            },
            Padding = {
                Left = 0,
                Right = 0,
                Top = 0,
                Bottom = 0
            },
            Margin = {
                Left = 0,
                Right = 0,
                Top = 0,
                Botton = 0
            },
            BorderStyle = {
                None = false,
                Bracket = false,
                Solid = true,
                Dashed = false,
                Dotted = false
            },
            Parent = nil,
            TabIndex = 0,
            Text = "",
            Name = "",
            Location = {
                X = 0,
                Y = 0
            }
        },
        events = {
            AutoSizeChanged = function()
            end,
            BackColorChanged = function()
            end,
            ForeColorChanged = function()
            end,
            EnabledChanged = function()
            end,
            VisibleChanged = function()
            end,
            MarginChanged = function()
            end,
            PaddingChanged = function()
            end,
            ParentChanged = function()
            end,
            SizeChanged = function()
            end,
            TabIndexChanged = function()
            end,
            TabStopChanged = function()
            end,
            TextChanged = function()
            end,
            GotFocus = function()
            end,
            LostFocus = function()
            end,
            KeyDown = function()
            end,
            KeyPress = function()
            end,
            KeyUp = function()
            end,
            MouseClick = function()
            end,
            MouseDoubleClick = function()
            end,
            MouseDown = function()
            end,
            MouseEnter = function()
            end,
            MouseHover = function()
            end,
            MouseLeave = function()
            end,
            MouseMove = function()
            end,
            MouseUp = function()
            end,
            MouseWheel = function()
            end
        },
        methods = {
            Contains = function()
            end,
            Focus = function()
            end,
            Hide = function()
            end,
            Show = function()
            end,
            ResetText = function()
            end,
            ResetForeColor = function()
            end,
            ResetBackColor = function()
            end,
            Select = function()
            end,
            ToString = function()
            end
        }
    }
    local meta = {
        __newindex = function(self, key, value)
            if rawget(self, "properties")[key] ~= nil then
                if type(rawget(self, "properties")[key]) == type(value) then
                    rawset(rawget(self, "properties"), key, value)
                else
                    print("Type mismatch")
                end
            end
            if rawget(self, "events")[key] ~= nil then
                if type(value) == "function" then
                    rawset(rawget(self, "events"), key, value)
                else
                    print("Event must be a function")
                end
            end
            if rawget(self, "methods")[key] ~= nil then
                if type(value) == "function" then
                    rawset(rawget(self, "methods"), key, value)
                else
                    print("Method must be a function")
                end
            end

            -- Events
            if rawget(self, "properties")[key] ~= nil then
                if key == "AutoSize" then
                    self.AutoSizeChanged()
                elseif key == "BackColor" then
                    self.BackColorChanged()
                elseif key == "ForeColor" then
                    self.ForeColorChanged()
                elseif key == "Enabled" then
                    self.EnabledChanged()
                elseif key == "Visible" then
                    self.VisibleChanged()
                elseif key == "Margin" then
                    self.MarginChanged()
                elseif key == "Padding" then
                    self.PaddingChanged()
                elseif key == "Parent" then
                    self.ParentChanged()
                elseif key == "Size" then
                    self.SizeChanged()
                elseif key == "TabIndex" then
                    self.TabIndexChanged()
                elseif key == "TabStop" then
                    self.TabStopChanged()
                elseif key == "Text" then
                    self.TextChanged()
                elseif key == "Focused" then
                    if rawget(self, "properties")["Focused"] then
                        self.GotFocus()
                    else
                        self.LostFocus()
                    end
                end
            end
        end,
        __index = function(self, key)
            if rawget(self, "properties")[key] ~= nil then
                return rawget(self, "properties")[key]
            elseif rawget(self, "events")[key] ~= nil then
                return rawget(self, "events")[key]
            elseif rawget(self, "methods")[key] ~= nil then
                return rawget(self, "methods")[key]
            else
                return nil
            end
        end
    }
    setmetatable(control, meta)
    return control
end

--- Creates a new button
---@param name string
---@param x number
---@param y number
---@param text string
---@param func function
---@param foreColor table
---@param backColor table
---@return table
function ui.button(name, x, y, text, func, foreColor, backColor)
    local button = control()
    button.Name = name or "button"
    button.Location = {
        X = x or 0,
        Y = y or 0
    }
    button.Text = text or ""
    button.ForeColor = foreColor or {255, 255, 255, 255}
    button.BackColor = backColor or {0, 0, 0, 255}

    -- Control Methods
    button.Contains = function(control)
        if type(control) == "table" then
            if control.Parent == button then
                return true
            end
        end
        return false
    end
    button.Focus = function()
        button.Focused = true
    end
    button.Hide = function()
        button.Visible = false
    end
    button.Show = function()
        button.Visible = true
    end
    button.ResetText = function()
        button.Text = ""
    end
    button.ResetForeColor = function()
        button.ForeColor = {255, 255, 255, 255}
    end
    button.ResetBackColor = function()
        button.BackColor = {0, 0, 0, 255}
    end
    button.Select = function()
        func()
    end
    button.ToString = function()
        return tostring(button)
    end

    -- Control Specific Properties
    button.Func = func or function()
    end

    --- Button's metatable
    local meta = getmetatable(button)
    meta.__tostring = function(self)
        local str = ""
        if self.BorderStyle.None then
            str = self.Text
        elseif self.BorderStyle.Bracket then
            str = "[" .. self.Text .. "]"
        elseif self.BorderStyle.Solid then
            str = "|" .. self.Text .. "|"
        elseif self.BorderStyle.Dashed then
            str = "-" .. self.Text .. "-"
        elseif self.BorderStyle.Dotted then
            str = "." .. self.Text .. "."
        end
        return str
    end
    setmetatable(button, meta)
    return button
end

return ui
