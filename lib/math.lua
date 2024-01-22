local mathLib = {}

-- Copy all functions from math to mathLib
for k, v in pairs(math) do
    mathLib[k] = v
end

--- Returns clamped value between min and max
---@param value number
---@param min number
---@param max number
---@return number
function mathLib.clamp(value, min, max)
    return mathLib.min(mathLib.max(value, min), max)
end

--- Returns a rounded value
---@param value number
---@param decimal number
---@return number
function mathLib.round(value, decimal)
    local mult = 10 ^ (decimal or 0)
    return mathLib.floor(value * mult + 0.5) / mult
end

--- Returns the sign of a value
---@param value number
---@return number
function mathLib.sign(value)
    return value >= 0 and 1 or -1
end

--- Returns lerp value
---@param value number
---@param min number
---@param max number
---@return number
function mathLib.lerp(value, min, max)
    return min + (max - min) * value
end

--- Returns step value
---@param value number
---@param min number
---@param max number
---@return number
function mathLib.step(value, min, max)
    return value < min and min or (value > max and max or value)
end

--- Returns smoothstep value
---@param value number
---@param min number
---@param max number
---@return number
function mathLib.smoothstep(value, min, max)
    local x = mathLib.clamp((value - min) / (max - min), 0, 1)
    return x * x * (3 - 2 * x)
end

--- Returns inverse lerp value
---@param value number
---@param min number
---@param max number
---@return number
function mathLib.inverseLerp(value, min, max)
    return (value - min) / (max - min)
end

--- Returns remap value
---@param value number
---@param min1 number
---@param max1 number
---@param min2 number
---@param max2 number
---@return number
function mathLib.remap(value, min1, max1, min2, max2)
    return mathLib.lerp(mathLib.inverseLerp(value, min1, max1), min2, max2)
end

--- Returns a boolean if value is even
---@param value number
---@return boolean
function mathLib.isEven(value)
    if (value % 2) == 0 then
        return true
    else
        return false
    end
end

-- Returns a boolean if value is prime number
---@param value number
---@return boolean
function mathLib.isPrime(value)
    for i = 2, value ^ (1 / 2) do
        if (value % i) == 0 then
            return false
        end
    end
    return true
end

--- Returns a factorial value
---@param value number
---@return number
function mathLib.factorial(value)
    if value == 0 then
        return 1
    else
        return value * mathLib.factorial(value - 1)
    end
end

--- Returns the greatest common divisor
---@param a number
---@param b number
---@return number
function mathLib.gcd(a, b)
    if b == 0 then
        return a
    else
        return mathLib.gcd(b, a % b)
    end
end

--- Returns the least common multiple
---@param a number
---@param b number
---@return number
function mathLib.lcm(a, b)
    return (a * b) / mathLib.gcd(a, b)
end

print("Hello")

return mathLib
