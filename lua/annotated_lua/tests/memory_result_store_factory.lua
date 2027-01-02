-- create_memory_result_store_factory(basis) -> a function like `cache` of the checker's `outside` that makes a store in memory, which has everything else of basis,
-- the real store or nil.
return function(basis)
	return function()
		local entries, store = {}, {}
		for name, field in pairs(basis or {}) do
			store[name] = field
		end
		store.get = function(key) return entries[key] end
		store.has = function(key) return entries[key] ~= nil end
		store.put = function(key, value) entries[key] = value end
		store.finish = function() end
		return store
	end
end
