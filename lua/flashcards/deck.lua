-- Cards to learn by heart: a question, an answer, and when it's asked again, which is just before it would be forgotten. docs/notes.md has why this isn't about notes alone.
--
--   Deck: it can be used as a finding.Findable of Cards. name: for people
--     find(wanted, told): words are looked for in questions and answers. A card has the property "tag"
--     list_due(told): what is to be learned now, in the order in which whoever keeps them would ask. New ones, too, as many as they want in a day
--     add_card(card, told): Fails if there is one with this question, where that isn't possible twice. nil: none can be made here
--   Card: as it was when it was told. question, answer: blocks of a document, so also with formulas and pictures. The answer is without the question
--     comes_back_at_unix_seconds: nil: it was never asked. is_due
--     grade(how, told): how well it was known; tells the Card as it is then. It fails if somebody has changed or graded it since, so that it doesn't count twice
--       "forgotten": it comes back soon. "hard", "good", "easy": later and later. How much later is up to whoever keeps it
--     change(text, told): its Card with another question and answer. remove(told): the note of it goes, with the other cards that were made of that. nil: it isn't done here, but where it was written
--     read_note(told): the page that it's in, where it's a part of a note. nil: it isn't
local notebooks = require("notes.notebook")
local documents = require("documents.document")
local finding = require("search.searchable")
local property = require("search.property")
local results = require("results")

local M = {}

--: local Running = results.Operation
--: Grade = OneOf("forgotten", "hard", "good", "easy")
--: NewText = { question = List(documents.DocumentBlock), answer = List(documents.DocumentBlock) }
local Card = {} --: is_interface(Card)
Card.question = {} --: is_interface_field(Card.question, List(documents.DocumentBlock))
Card.answer = {} --: is_interface_field(Card.answer, List(documents.DocumentBlock))
Card.properties = {} --: is_interface_field(Card.properties, List(property.Property))
Card.comes_back_at_unix_seconds = {} --: is_interface_field(Card.comes_back_at_unix_seconds, Optional(Number))
Card.is_due = {} --: is_interface_field(Card.is_due, Boolean)
function Card.is_same_as(other_flashcard)
	--: is(other_flashcard, Card)
	--: returns(Boolean)
end
function Card.grade(review_grade, on_card_grade_result)
	--: is(review_grade, Grade)
	--: is(on_card_grade_result, results.ResultCallback(Card))
	--: returns(Running)
end
Card.change = {} --: is_interface_field(Card.change, Optional(Function({ NewText, results.ResultCallback(Card) }, { Running })))
Card.remove = {} --: is_interface_field(Card.remove, Optional(Function({ results.ResultCallback(results.NoValue) }, { Running })))
Card.read_note = {} --: is_interface_field(Card.read_note, Optional(Function({ results.ResultCallback(notebooks.Page) }, { Running })))
--: NewCard = { question = List(documents.DocumentBlock), answer = List(documents.DocumentBlock), properties = List(property.Property) }
local Deck = {} --: is_interface(Deck)
Deck.name = {} --: is_interface_field(Deck.name, String)
function Deck.find_items(search_conditions, on_deck_find_items_result)
	--: is(search_conditions, List(property.Condition))
	--: is(on_deck_find_items_result, results.ResultCallback(results.ListPage(Card)))
	--: returns(Running)
end
function Deck.list_due(on_deck_list_due_result)
	--: is(on_deck_list_due_result, results.ResultCallback(List(Card)))
	--: returns(Running)
end
Deck.add_flashcard = {} --: is_interface_field(Deck.add_flashcard, Optional(Function({ NewCard, results.ResultCallback(Card) }, { Running })))
--: extends(Deck, finding.SearchableSource(Card))

-- The flashcards that match all conditions. A flashcard is searched by its properties, and by "question" and "answer" as texts.
function M.list_flashcards_matching_conditions(flashcards, search_conditions)
	--: is(flashcards, List(Card)); is(search_conditions, List(property.Condition))
	--: returns(List(Card))
	local matching = {}
	--: is(matching, List(Card))
	for _, flashcard in ipairs(flashcards) do
		local searched_properties = { { discriminator = "text", name = "question", text = documents.plain_text_from_blocks(flashcard.question) }, { discriminator = "text", name = "answer", text = documents.plain_text_from_blocks(flashcard.answer) } }
		--: is(searched_properties, List(property.Property))
		for _, own_property in ipairs(flashcard.properties) do searched_properties[#searched_properties + 1] = own_property end
		if property.matches_conditions(searched_properties, search_conditions) then matching[#matching + 1] = flashcard end
	end
	return matching
end

M.Card, M.Deck = Card, Deck
M.deck_interface_function_effects = {
	[Card.grade] = { is_safe_to_repeat = true },
	[Card.change] = { is_safe_to_repeat = true },
	[Card.remove] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Card.read_note] = { changes_nothing_observable = true },
	[Deck.find_items] = { changes_nothing_observable = true },
	[Deck.list_due] = { changes_nothing_observable = true },
}
--: is(M.deck_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
