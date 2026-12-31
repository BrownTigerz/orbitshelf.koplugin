-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- Placeholder descriptions (test66, TK): playful, genre-aware filler for a
-- book with no saved description, from TK's 125-entry set (5 per genre
-- bucket, 10 General). Every entry starts with the disclaimer, in the data
-- itself, so any surface that shows one shows the disclaimer with it.
-- Claims a genre label alone cannot support are hedged (a classic's age or
-- reputation, a drama's promise, a biography subject being notable or every
-- detail real, a romance ending happily, self-help working, a cookbook
-- containing recipes, a comic using panels or colour, a General entry
-- recommending the book).
--
-- DISPLAY ONLY. A placeholder is picked at draw time and shown; it is never
-- written to rec.description (or anywhere else), never persisted, synced,
-- searched, or sent to BookOrbit. Callers must keep it in a local.
--
-- Pure Lua, no KOReader requires, so the test environment can load it alone.
local Placeholder = {}

Placeholder.DISCLAIMER = "This is not the real book description."

-- bucket key -> entries (each already carrying the disclaimer)
Placeholder.entries = {
    classics = {
        "This is not the real book description. No description was saved for this one, which feels very on brand for a classic. Expect big questions, complicated people, and at least one decision everyone will be thinking about long after the last page. Whether it is a recent favourite or has been read for generations, it is keeping its reasons to itself.", -- Classics 1
        "This is not the real book description. A book filed with the classics, where people apparently had unlimited time to contemplate life, society and the meaning of everything. You may find thoughtful writing, enduring-seeming themes and a healthy amount of human complexity. Some things never go out of fashion, including overthinking.", -- Classics 2
        "This is not the real book description. No blurb, just a place among the classics, whatever its age or reputation. Somewhere between the pages, you may encounter thoughtful observations, memorable ideas and people making questionable decisions. Other readers may have had their say; now it is your turn.", -- Classics 3
        "This is not the real book description. Consider this an invitation to visit a different perspective without having to purchase a period costume. You may find enduring-seeming themes, distinctive prose and a glimpse into concerns that may or may not belong to another generation. Human nature, as it turns out, has never been particularly good at updating itself.", -- Classics 4
        "This is not the real book description. A book shelved with the classics, whether it is genuinely old or simply treated that way. Whether you are here for the language, the ideas or the reputation, there may be something worth exploring. Just remember that people were having complicated feelings long before social media existed.", -- Classics 5
    },
    drama = {
        "This is not the real book description. Life is complicated, people are complicated, and apparently nobody involved has considered simply having a sensible conversation. You may find emotional depth, difficult situations and plenty of human behaviour to contemplate. Somewhere in the middle, someone will probably need a very long cup of tea.", -- Drama 1
        "This is not the real book description. No description was provided, but the genre suggests that everything is probably going wonderfully. You may find meaningful moments, complicated relationships and emotions that refuse to stay politely in the background. Sometimes the quietest situations have the most to say.", -- Drama 2
        "This is not the real book description. Welcome to the wonderful world of human complexity, where decisions have consequences and nobody seems to have read the instruction manual. This may offer an exploration of emotions, relationships and the situations that make life interesting. Bring your patience; people can be exhausting.", -- Drama 3
        "This is not the real book description. A little tension, a little heartache and a healthy reminder that life rarely follows a neatly organised plan. You may find character-driven themes and moments worth reflecting on. Happiness may be involved, but it has apparently declined to provide a schedule.", -- Drama 4
        "This is not the real book description. Some books are about grand adventures; others are about the extraordinary difficulty of being human. This one belongs in the latter neighbourhood. You may find emotions, personal struggles and enough complexity to make an ordinary Tuesday look refreshingly straightforward.", -- Drama 5
    },
    mystery = {
        "This is not the real book description. Something is missing, something is suspicious, and unfortunately the description is not cooperating. Expect questions, clues and the irresistible temptation to figure things out before everyone else. Trust nobody, question everything, and perhaps stop investigating the bookshelf.", -- Mystery 1
        "This is not the real book description. A little uncertainty never hurt anyone. Probably. This genre promises puzzles, unanswered questions and the satisfaction of connecting pieces that may or may not belong together. The truth is out there, although it has apparently forgotten to submit its description.", -- Mystery 2
        "This is not the real book description. There are questions to be answered, details to be examined and possibilities to be considered. Whether you enjoy following clues or confidently accusing the wrong person, this is territory for curious minds. Your detective career begins with absolutely no useful information.", -- Mystery 3
        "This is not the real book description. Every mystery starts somewhere, usually with something that does not quite add up. Expect intrigue, unexpected possibilities and the pleasure of wondering what is really going on. The only confirmed mystery so far is where the blurb went.", -- Mystery 4
        "This is not the real book description. Not everything is as straightforward as it first appears, and that is rather the point. Prepare for a genre built around curiosity, uncertainty and the occasional moment of sudden understanding. Keep your theories handy; they may need revising.", -- Mystery 5
    },
    thriller = {
        "This is not the real book description. Fasten your seatbelt, because apparently sitting comfortably is not part of the plan. Expect tension, urgency and the sort of atmosphere that makes checking the next page feel like an emergency. The description has disappeared, which is an unnecessarily dramatic start.", -- Thriller 1
        "This is not the real book description. Somewhere between curiosity and outright suspicion lies the perfect thriller. This genre specialises in high stakes, mounting tension and situations that refuse to let anyone relax. A peaceful reading session may be possible, but no guarantees.", -- Thriller 2
        "This is not the real book description. Time may be important, decisions may be dangerous, and somebody probably should have thought things through earlier. Expect a reading experience built around suspense and anticipation. Put the kettle on before things get complicated.", -- Thriller 3
        "This is not the real book description. If you enjoy tension, uncertainty and the feeling that something important is just around the corner, you are in the right place. This genre knows how to keep readers engaged and comfortable assumptions thoroughly uncomfortable. Deep breaths are entirely optional.", -- Thriller 4
        "This is not the real book description. Ordinary circumstances have a habit of becoming rather extraordinary in this corner of the bookshelf. Expect urgency, unexpected complications and plenty of reasons to keep turning pages. Your bedtime might want to negotiate some additional time.", -- Thriller 5
    },
    romance = {
        "This is not the real book description. Ah, love. Complicated, unpredictable and apparently responsible for an impressive amount of literature. Expect matters of the heart, emotional connections and the possibility that someone needs to learn how to communicate. Fortunately, fictional feelings rarely come with actual relationship counselling bills.", -- Romance 1
        "This is not the real book description. A little affection, a little uncertainty and perhaps a questionable understanding of personal space. This genre celebrates connection, chemistry and the many ways people navigate matters of the heart. A happily-ever-after may or may not be on the cards; the genre alone is not telling.", -- Romance 2
        "This is not the real book description. For readers who believe that life is better with a little warmth and a generous helping of feelings. Expect themes of connection, affection and the complicated business of getting along with another human being. Butterflies are welcome; unnecessary drama is apparently included.", -- Romance 3
        "This is not the real book description. Sometimes all it takes is the right connection to make an ordinary situation feel extraordinary. This genre explores love, relationships and the wonderfully unpredictable nature of human affection. Emotional investment is likely, although the refund policy remains unclear.", -- Romance 4
        "This is not the real book description. A celebration of love in all its complicated, awkward and occasionally ridiculous forms. Expect feelings, personal connections and the sort of emotional questions that make readers smile at their screens. Just remember, unlike fictional characters, real people rarely come with perfectly timed declarations.", -- Romance 5
    },
    fantasy = {
        "This is not the real book description. Welcome to a world where the impossible is merely having a slightly unusual day. Expect imagination, extraordinary possibilities and perhaps a healthy disregard for the laws of physics. Ordinary life will still be waiting when you return, unfortunately.", -- Fantasy 1
        "This is not the real book description. Somewhere beyond the familiar lies a place where imagination gets to make the rules. This genre invites you into extraordinary settings filled with wonder, possibility and the occasional suspiciously convenient magical solution. Practical explanations are not required.", -- Fantasy 2
        "This is not the real book description. Leave your everyday expectations at the door. Here, the unusual is normal, the impossible is negotiable and reality may have taken the afternoon off. Prepare for an imaginative escape from the ordinary.", -- Fantasy 3
        "This is not the real book description. Not everything needs to make sense, and sometimes that is precisely the appeal. Expect imaginative ideas, extraordinary possibilities and a world where the rules can be considerably more interesting than the ones outside your window. Please do not attempt magic before breakfast.", -- Fantasy 4
        "This is not the real book description. A little wonder goes a long way, especially when reality has been behaving itself rather too much lately. This genre celebrates imagination, adventure and possibilities that ordinary life cannot quite accommodate. Dragons, magic and mysterious forces may or may not be involved; your imagination is invited to fill the gaps.", -- Fantasy 5
    },
    science_fiction = {
        "This is not the real book description. The future is looking interesting, although nobody has confirmed whether the robots have learned to do the laundry yet. Expect big ideas, technological possibilities and questions about humanity's place in an ever-changing universe. Space is vast, and apparently so is the potential for complications.", -- Science Fiction 1
        "This is not the real book description. What happens when imagination meets technology, science and a generous disregard for current limitations? You get a genre that explores possibilities beyond the familiar. The future may be bright, strange or mildly concerning, but it is rarely boring.", -- Science Fiction 2
        "This is not the real book description. Somewhere between scientific curiosity and pure speculation lies a universe of possibilities. Expect imaginative concepts, futuristic thinking and questions that make everyday technology seem rather primitive. Your current smartphone is probably feeling inadequate already.", -- Science Fiction 3
        "This is not the real book description. Reality is interesting, but what if it worked differently? This genre explores alternative futures, extraordinary technologies and the many directions human curiosity might take us. Please keep your expectations of teleportation appropriately managed.", -- Science Fiction 4
        "This is not the real book description. Prepare to look beyond the familiar and consider what might exist just around the next technological breakthrough. Expect big questions, inventive possibilities and a healthy dose of wonder about what comes next. The future has not sent a description, but it does appear to have excellent ambitions.", -- Science Fiction 5
    },
    horror = {
        "This is not the real book description. For readers who enjoy a little unease with their evening entertainment. Expect eerie possibilities, unsettling ideas and the delightful suspicion that something is not quite right. Perhaps leave a light on; the electricity bill can deal with the consequences.", -- Horror 1
        "This is not the real book description. Not every reading experience is designed to make you feel cosy. This genre explores fear, dread and the strange corners of the imagination where sensible explanations go to retire. Read at your own pace, preferably with the door firmly shut.", -- Horror 2
        "This is not the real book description. A quiet room, a turning page and the sudden feeling that you should probably check the hallway. Horror is all about atmosphere, tension and the things that make ordinary surroundings feel unfamiliar. Sleep is still available, although it may require a little negotiation.", -- Horror 3
        "This is not the real book description. Somewhere between curiosity and the instinct to look away is the territory this genre calls home. Expect unsettling themes, creeping uncertainty and plenty of opportunities for your imagination to become unhelpfully enthusiastic. The shadows have not provided a comment.", -- Horror 4
        "This is not the real book description. Welcome to the less comfortable side of the bookshelf, where the familiar can feel strange and the unexplained gets plenty of attention. This genre knows that anticipation can be every bit as effective as a fright. Enjoy the chills; perhaps reconsider reading this in a dark basement.", -- Horror 5
    },
    historical_fiction = {
        "This is not the real book description. A chance to step into another era without the inconvenience of travelling by horse or learning the local customs. Expect the past to provide a backdrop for human experiences, changing times and timeless complications. History may be behind us, but people have always been people.", -- Historical Fiction 1
        "This is not the real book description. The calendar says another time; the human condition says business as usual. This genre blends the atmosphere of the past with the possibilities of storytelling, inviting readers to consider how life might have felt in another age. Comfortable shoes and modern plumbing are not guaranteed.", -- Historical Fiction 2
        "This is not the real book description. Explore the appeal of a world shaped by different customs, expectations and historical circumstances. Expect a sense of time and place, along with the enduring questions that connect generations. The past may be distant, but apparently nobody there had everything figured out either.", -- Historical Fiction 3
        "This is not the real book description. A literary visit to another chapter of human history, no time machine required. This genre offers room for period atmosphere, social change and the everyday realities of lives lived in different times. Please enjoy the journey without attempting to correct everyone's fashion choices.", -- Historical Fiction 4
        "This is not the real book description. History supplies the setting; human nature supplies the complications. Expect an imaginative look at life in another era, where familiar feelings meet unfamiliar circumstances. It is a reminder that the world changes considerably faster than people do.", -- Historical Fiction 5
    },
    literary_fiction = {
        "This is not the real book description. For readers who enjoy taking their time, noticing the details and occasionally staring into the middle distance after a particularly thoughtful passage. Expect an emphasis on language, ideas and the complexity of ordinary life. The plot may move at its own pace; it has clearly not checked your calendar.", -- Literary Fiction 1
        "This is not the real book description. Not every book needs to race towards a finish line. This genre makes room for observation, nuance and the small details that can say surprisingly large things. Bring your curiosity and perhaps a little patience; subtlety does not usually shout.", -- Literary Fiction 2
        "This is not the real book description. A space for thoughtful writing, layered ideas and the beautifully messy business of being human. Expect room for reflection and a reading experience that may stay with you beyond the final page. The meaning is not always delivered with a helpful label.", -- Literary Fiction 3
        "This is not the real book description. Sometimes the most interesting journeys happen in the mind rather than across a map. This genre explores language, perspective and the intricacies of everyday existence. Take your time; not everything worth noticing comes with a flashing sign.", -- Literary Fiction 4
        "This is not the real book description. Consider this an invitation to pay attention: to people, to moments and to the details that are easy to overlook. Literary fiction often finds plenty to explore in the ordinary, which is fortunate because the extraordinary is not always available on weekdays. Expect ideas that may follow you around for a while.", -- Literary Fiction 5
    },
    young_adult = {
        "This is not the real book description. Growing up is already a complicated project, and apparently nobody has supplied a proper instruction manual. Expect themes of identity, change, friendship and figuring out where you fit in. Mistakes may happen; that is practically part of the curriculum.", -- Young Adult 1
        "This is not the real book description. For the stage of life when everything feels important, the future feels enormous and one awkward conversation can occupy an entire afternoon. This genre makes room for discovery, challenges and the business of becoming yourself. Adult supervision may be optional, but snacks are recommended.", -- Young Adult 2
        "This is not the real book description. Big feelings, new perspectives and the exciting uncertainty of what comes next. Expect themes that speak to growing independence, relationships and finding your own direction. Nobody has all the answers, which is inconvenient but strangely reassuring.", -- Young Adult 3
        "This is not the real book description. A little self-discovery goes a long way, especially when the world seems determined to change the rules every five minutes. This genre explores the challenges and possibilities of growing up. Take a deep breath; being a work in progress is perfectly acceptable.", -- Young Adult 4
        "This is not the real book description. Life is full of firsts, difficult choices and moments that somehow feel both enormous and ordinary. Expect an exploration of growing up, finding connection and working out what matters. There may be lessons here, but thankfully nobody has assigned homework.", -- Young Adult 5
    },
    childrens = {
        "This is not the real book description. A little imagination can turn an ordinary day into something wonderful. This corner of the bookshelf celebrates curiosity, discovery and the joy of seeing the world with fresh eyes. Grown-ups are welcome too, especially if they promise not to skip ahead.", -- Children's 1
        "This is not the real book description. Big adventures can begin with small ideas, and learning something new is always worth celebrating. Expect a friendly reading experience with room for wonder, laughter and questions. There are no silly questions here, although there may be a few silly grown-ups.", -- Children's 2
        "This is not the real book description. Made for curious minds and readers with places to go, things to learn and possibly a snack to finish first. This genre is full of opportunities to explore ideas, enjoy imagination and discover something interesting. Reading glasses are optional; enthusiasm is not.", -- Children's 3
        "This is not the real book description. Step into a world where curiosity gets a starring role and imagination is allowed to run around a little. Expect a cheerful invitation to explore, wonder and enjoy the simple magic of reading. Bedtime negotiations may still be required.", -- Children's 4
        "This is not the real book description. Every reader starts somewhere, and every page is another chance to discover something new. This genre welcomes imagination, questions and the occasional giggle along the way. Just remember that one more page can become twelve remarkably quickly.", -- Children's 5
    },
    biography = {
        "This is not the real book description. One life, many experiences, and a reminder that people are rarely as straightforward as a short introduction suggests. You may find an opportunity to consider a life story, choices and the experiences that may shape an individual. The details are theirs; the curiosity is yours.", -- Biography 1
        "This is not the real book description. Behind every name is a life made up of decisions, challenges, achievements and ordinary days. This genre invites readers to look more closely at a person's experiences and the world around them. Whether every detail is documented or partly retold, a life is quite capable of being complicated.", -- Biography 2
        "This is not the real book description. A chance to learn about a life beyond a headline, a photograph or a name, familiar or otherwise. Expect reflection on experiences, influences and the events that help shape a person's path. Everyone has a story, even if some people are better at keeping a diary.", -- Biography 3
        "This is not the real book description. People are shaped by where they begin, what they encounter and the choices they make along the way. This genre offers a window into an individual's life and the wider world around it. Consider it a reminder that nobody arrives fully assembled.", -- Biography 4
        "This is not the real book description. An invitation to spend time with someone else's experiences and see the world from a different perspective. You may find context from a life, personal milestones and the complexities that come with being human. The subject may be well known or not at all, and the small details can matter either way.", -- Biography 5
    },
    history = {
        "This is not the real book description. The past has a habit of leaving behind questions, lessons and an impressive collection of questionable hairstyles. This genre explores the events, people and changes that have shaped the world. Yesterday may be over, but it is clearly not finished being interesting.", -- History 1
        "This is not the real book description. A look backwards, because understanding how we arrived here can be surprisingly useful. Expect context, events and the long chain of decisions that helped shape the world around us. History never repeats itself perfectly, but it does seem to enjoy familiar themes.", -- History 2
        "This is not the real book description. Before today became today, a great many things happened. This genre makes room to explore the people, places, ideas and turning points that shaped different times. The past has plenty to say, although it rarely keeps things brief.", -- History 3
        "This is not the real book description. A journey through the events and circumstances that helped make the present what it is. Expect discoveries, changing perspectives and reminders that the world has never stood still for very long. At least the problems of the past came with different paperwork.", -- History 4
        "This is not the real book description. The past is full of ambition, invention, conflict, cooperation and people trying to work things out with the information they had. This genre offers a chance to explore those moments and understand their wider significance. Context: considerably more useful than a time machine.", -- History 5
    },
    self_help = {
        "This is not the real book description. A little perspective, a few ideas some readers may find useful and the possibility of thinking about a slightly more organised version of yourself. This genre is often shelved with reflection, personal growth and practical inspiration, though none of that is guaranteed. Any results may require effort, which is terribly inconvenient.", -- Self-Help 1
        "This is not the real book description. Consider this a friendly invitation to pause, think and consider a few intentional changes. You may find ideas about habits, mindset and navigating everyday challenges, whether or not they suit you. There is no magic shortcut promised here, but at least the journey comes with reading material.", -- Self-Help 2
        "This is not the real book description. Life rarely arrives with clear instructions, so people keep writing books about how to manage it. This genre often explores ways some people try to learn, grow and approach familiar challenges with fresh perspective. Nothing here promises a transformation, overnight or otherwise; even the laundry can wait.", -- Self-Help 3
        "This is not the real book description. For anyone interested in understanding themselves a little better and whether everyday life might work a little more smoothly. You may find encouragement to reflect, experiment and consider habits, useful or otherwise. Personal growth is a process, not a competitive sport with a leaderboard.", -- Self-Help 4
        "This is not the real book description. A chance to collect some ideas, question a few assumptions and consider what might, or might not, make life better. This genre is often concerned with practical change and the small decisions that may add up over time. Take what seems helpful, leave what does not, and remember to actually drink some water.", -- Self-Help 5
    },
    business = {
        "This is not the real book description. Ideas, decisions, plans and the eternal challenge of getting people to agree on what the spreadsheet means. This genre explores the world of work, organisations and making things happen. Ambition is welcome; meetings that could have been emails are not.", -- Business 1
        "This is not the real book description. A look at the principles, people and decisions behind the world of business. Expect ideas about strategy, leadership, markets or the practical business of getting things done. Success may have a formula, but it probably does not fit neatly into one cell.", -- Business 2
        "This is not the real book description. For readers interested in how organisations operate, how ideas become action and why the word synergy keeps appearing in presentations. This genre offers room to think about work, management and commercial life. Coffee is optional; asking good questions is not.", -- Business 3
        "This is not the real book description. The business world is full of opportunities, challenges and people confidently using acronyms nobody has explained. Expect concepts and perspectives that can help make sense of how work and commerce function. Bring an open mind and a healthy suspicion of graphs without labels.", -- Business 4
        "This is not the real book description. Whether the goal is to build, lead, improve or simply understand, there is always more to learn about the world of business. This genre explores the decisions and systems behind professional life. May your plans be practical and your meetings mercifully short.", -- Business 5
    },
    science = {
        "This is not the real book description. Curiosity has a way of asking questions that ordinary explanations cannot quite satisfy. This genre explores the natural world, evidence and the ideas that help us understand how things work. Prepare to discover that reality is often stranger than a perfectly reasonable guess.", -- Science 1
        "This is not the real book description. A celebration of asking questions, testing ideas and changing your mind when the evidence says you should. Expect a look at the principles and discoveries that help explain the world around us. Wonder is encouraged; pretending to understand every diagram is not required.", -- Science 2
        "This is not the real book description. From tiny details to enormous questions, science gives curiosity somewhere productive to go. This genre makes room for observation, experimentation and the slow business of building knowledge. The universe is complicated, but at least it is willing to provide data.", -- Science 3
        "This is not the real book description. Here is an invitation to explore how the world works, why things happen and what we can learn by looking more closely. Expect evidence, ideas and the occasional fact that makes you reconsider something you thought was obvious. Questions are very much part of the package.", -- Science 4
        "This is not the real book description. The best discoveries often begin with someone asking, \"What happens if...?\" This genre explores the methods and ideas used to investigate the world. Keep your curiosity switched on; it is one of the few things that does not need charging.", -- Science 5
    },
    cookbooks = {
        "This is not the real book description. A little inspiration for the kitchen, where good intentions meet chopping boards and the occasional mysterious stain. You may find food-related ideas, with or without actual recipes, and reasons to look at your pantry with renewed optimism. Aprons are optional; remembering to preheat the oven is not.", -- Cookbooks 1
        "This is not the real book description. Whether you are an enthusiastic home cook or someone who considers toast a signature dish, there is always room to explore food. This genre celebrates ingredients, preparation and the pleasure of making something to eat. Any dishes are imaginary for now, and recipes may or may not be inside, but your appetite is not imaginary.", -- Cookbooks 2
        "This is not the real book description. A friendly nudge towards the kitchen and whatever culinary adventure the day has in mind. You may find inspiration for meals and flavours, and perhaps recipes for turning ingredients into something worth sharing. If there are ingredients to check, please check whether you actually have them before inviting everyone over.", -- Cookbooks 3
        "This is not the real book description. Good food has a remarkable ability to bring people together, even when the kitchen looks like a small weather event afterwards. This corner of the shelf is often about exploring the possibilities of cooking and eating well, whether through recipes or around them. Clean-up is regrettably not guaranteed to happen by itself.", -- Cookbooks 4
        "This is not the real book description. For days when dinner needs a little imagination and the usual rotation has become suspiciously repetitive. You may find ideas to inspire your time in the kitchen and perhaps a new favourite, though a recipe collection is not guaranteed. If you do cook something, taste-testing is encouraged; eating the entire preparation is a separate decision.", -- Cookbooks 5
    },
    comics = {
        "This is not the real book description. A story-shaped experience where words and pictures often share the workload, in whatever format this one uses. You may find visual imagination, expressive moments and a format that knows a well-placed image can say plenty. Reading quickly is possible, but enjoying the artwork deserves a little extra time.", -- Comics and Graphic Novels 1
        "This is not the real book description. For readers who appreciate a good combination of visual storytelling and written expression. This genre often gives images room to carry mood, movement and meaning alongside the words. A picture can be worth a thousand words, though captions, speech bubbles or neither may be doing the helping here.", -- Comics and Graphic Novels 2
        "This is not the real book description. Pages, and perhaps panels, and the delightful art of making a moment count. You may find a reading format where composition and illustration are part of the experience, not just decoration. Take your time; the pictures are not there merely to help you finish faster.", -- Comics and Graphic Novels 3
        "This is not the real book description. A visual corner of the bookshelf where visual creativity gets to do some serious storytelling. This genre often welcomes expressive artwork, inventive layouts and the interplay between image and text. No need to choose between looking and reading; both are the point.", -- Comics and Graphic Novels 4
        "This is not the real book description. Sometimes a few carefully arranged images, panels or otherwise, can communicate more than an entire committee meeting. You may find visual storytelling with room for style, expression and imagination. Follow the words, enjoy the artwork and try not to judge a book by the size of any speech bubbles it may or may not have.", -- Comics and Graphic Novels 5
    },
    poetry = {
        "This is not the real book description. A little language, a little rhythm and sometimes an entire universe tucked into a handful of lines. This genre invites readers to slow down, notice the details and let words do their work. There is no need to rush; even the pauses are part of the experience.", -- Poetry 1
        "This is not the real book description. For moments when ordinary sentences simply will not do. Expect language shaped with care, ideas expressed in unexpected ways and room for your own interpretation. Meaning may arrive immediately, eventually or while you are doing the dishes.", -- Poetry 2
        "This is not the real book description. Words can be small, feelings can be enormous and a line break can have surprisingly good timing. This genre explores expression, imagery and the music of language. Read it aloud if you like; the furniture is generally a forgiving audience.", -- Poetry 3
        "This is not the real book description. An invitation to listen closely to language and discover what can happen when words are arranged with intention. Expect room for reflection, emotion and multiple ways of seeing the same thing. Not every line needs explaining, which is a relief for everyone.", -- Poetry 4
        "This is not the real book description. Sometimes the shortest path to a big idea is a few carefully chosen words. This genre celebrates rhythm, imagery and the many possibilities of expression. Take a breath between lines; the page is not going anywhere.", -- Poetry 5
    },
    religion = {
        "This is not the real book description. A space to explore questions of meaning, belief, purpose and the ways people make sense of life. Expect ideas that invite thought, reflection and a closer look at the values that guide us. Certainty is not a requirement for curiosity.", -- Religion and Spirituality 1
        "This is not the real book description. People have long searched for meaning, connection and a sense of something larger than the everyday. This genre explores the beliefs, traditions and practices that shape those journeys. Bring an open mind and leave room for thoughtful questions.", -- Religion and Spirituality 2
        "This is not the real book description. An invitation to pause and consider the deeper questions that can get lost in the noise of daily life. Expect themes of reflection, values, faith or personal understanding. You do not need to have every answer before turning the page.", -- Religion and Spirituality 3
        "This is not the real book description. Across different traditions and perspectives, people have found many ways to explore purpose and the mysteries of existence. This genre offers space to consider those ideas with curiosity and care. A quiet moment may be the most useful reading accessory.", -- Religion and Spirituality 4
        "This is not the real book description. For readers interested in belief, inner life and the search for meaning. Expect room for reflection on values, connection and the questions that have occupied humanity for generations. The big questions are welcome; so is taking them one page at a time.", -- Religion and Spirituality 5
    },
    travel = {
        "This is not the real book description. A change of scenery without the need to locate your passport, pack a suitcase or argue with airport security. Expect the spirit of exploration, new perspectives and the appeal of places beyond the everyday. Comfortable shoes are recommended, even if you are only travelling from the sofa.", -- Travel 1
        "This is not the real book description. The world is a rather large place, and there is always somewhere new to learn about. This genre celebrates discovery, unfamiliar surroundings and the experiences that make travel memorable. Try not to book anything until you have checked the dates.", -- Travel 2
        "This is not the real book description. For curious minds with a taste for somewhere different. Expect inspiration to explore places, cultures and ways of life beyond your usual routine. The journey begins here, and thankfully there is no luggage weight limit.", -- Travel 3
        "This is not the real book description. Sometimes a fresh perspective is only a destination away. This genre invites readers to look beyond familiar streets and consider the people, places and experiences that make the world interesting. No boarding pass required, although snacks remain advisable.", -- Travel 4
        "This is not the real book description. A little wanderlust can make even an ordinary afternoon feel full of possibility. Expect a celebration of exploration, discovery and the many reasons people set out to see somewhere new. Your calendar may already be nervous.", -- Travel 5
    },
    humour = {
        "This is not the real book description. A book that has arrived without a description, which is either a clever joke or an administrative failure. Expect the general spirit of amusement, absurdity and seeing the lighter side of things. If you laugh out loud, please accept our apologies to anyone nearby.", -- Humour 1
        "This is not the real book description. Life is serious enough already, so there is no harm in making room for a few laughs. This genre celebrates wit, silliness and the occasional observation that feels uncomfortably accurate. Dignity is optional; enjoying yourself is encouraged.", -- Humour 2
        "This is not the real book description. For readers who appreciate a good joke, an unexpected turn of phrase or the simple pleasure of not taking everything quite so seriously. Expect a lighter approach to the business of being human. Groaning at a pun still counts as a reaction.", -- Humour 3
        "This is not the real book description. Sometimes the best response to life's complications is to find something ridiculous about them. This genre makes room for wit, playful observations and moments of welcome absurdity. Please keep beverages away from the screen during particularly funny passages.", -- Humour 4
        "This is not the real book description. A small invitation to loosen up, enjoy the absurdities and remember that not every situation requires a serious face. Expect a reading experience with laughter somewhere in its general vicinity. Side effects may include repeating jokes to people who have already heard them.", -- Humour 5
    },
    general = {
        "This is not the real book description. No description was saved for this book, so we are going to let a little mystery do the talking. Whatever awaits inside, there is a whole reading experience ready to be discovered. Consider this the literary equivalent of an unopened parcel, minus the questionable delivery estimate.", -- General 1
        "This is not the real book description. The description appears to have taken the day off. Fortunately, the book itself is still here, patiently waiting to be opened and judged on its own merits. Turn a page and see what all the fuss might be about.", -- General 2
        "This is not the real book description. A book with no introduction is still a book with somewhere to begin. Its subject, style and surprises are for you to discover, one page at a time. We would tell you more, but apparently the blurb department has gone for lunch.", -- General 3
        "This is not the real book description. Sometimes the best way to find out what a book is about is to read it. Revolutionary, we know. This one comes without a handy summary, leaving you free to approach it with curiosity and absolutely no preconceptions.", -- General 4
        "This is not the real book description. The details are missing, the possibilities are wide open and the first page is doing all the heavy lifting. Whether this becomes a new favourite or an interesting detour, at least the discovery is yours. No description, no expectations, no problem.", -- General 5
        "This is not the real book description. We could invent a grand introduction, but that would be a rather strange way to begin a reading experience. Instead, here is a simple invitation to explore whatever these pages have waiting. The book can introduce itself.", -- General 6
        "This is not the real book description. This book has chosen to keep its description private. We respect its decision, even if it makes our little book page look slightly underprepared. Open it up and let the actual words do the explaining.", -- General 7
        "This is not the real book description. A blank description can mean many things: missing metadata, a forgotten upload or a book that enjoys maintaining an air of mystery. Whatever the reason, the pages are ready when you are. Curiosity makes an excellent starting point.", -- General 8
        "This is not the real book description. No summary, no sales pitch and no carefully selected adjectives trying to convince you of anything. Just a book waiting to be read. Sometimes that is more than enough.", -- General 9
        "This is not the real book description. The usual introduction is unavailable, so please enjoy this entirely unhelpful placeholder, which is not a recommendation either way. There may be ideas, discoveries, entertainment or something completely unexpected inside. Only one way to find out.", -- General 10
    },
}

Placeholder.buckets = {
    "classics", "drama", "mystery", "thriller", "romance", "fantasy",
    "science_fiction", "horror", "historical_fiction", "literary_fiction",
    "young_adult", "childrens", "biography", "history", "self_help",
    "business", "science", "cookbooks", "comics", "poetry", "religion",
    "travel", "humour", "general",
}

function Placeholder.count()
    local n = 0
    for _i, key in ipairs(Placeholder.buckets) do n = n + #(Placeholder.entries[key] or {}) end
    return n
end

-- "Science-Fiction & Fantasy!" -> "science fiction and fantasy";
-- apostrophes go ("Children's" -> "childrens"), other punctuation is a space
local function normalize(s)
    if type(s) ~= "string" then return nil end
    s = s:lower():gsub("&", " and "):gsub("'", ""):gsub("[^%w]+", " ")
    s = s:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    return s ~= "" and s or nil
end
Placeholder._normalize = normalize

-- Multi-genre priority, by tier, then by the order the tags were given in:
--   1 format / audience (a children's fantasy is shown as children's, a
--     graphic-novel romance as comics, a poetry collection as poetry)
--   2 classics (a designation, not a plot genre: a classic romance reads
--     as a classic first)
--   3 a specific genre, in tag order (the source's own order decides
--     between e.g. Mystery and Thriller, Biography and Travel)
--   4 broad fiction (Literary / Drama yield to anything more specific)
--   5 general (no genre, an unmapped tag, or a tag with no honest bucket)
local TIER = {
    comics = 1, childrens = 1, young_adult = 1, poetry = 1, cookbooks = 1,
    classics = 2,
    mystery = 3, thriller = 3, romance = 3, fantasy = 3, science_fiction = 3,
    horror = 3, historical_fiction = 3, biography = 3, history = 3,
    self_help = 3, business = 3, science = 3, religion = 3, travel = 3,
    humour = 3,
    literary_fiction = 4, drama = 4,
    general = 5,
}

-- normalized tag -> bucket. Common tags with no bucket of their own map to
-- the nearest honest bucket, or to general when none fits (true crime,
-- philosophy, art, sports...): a general entry still loses to any real
-- genre tag on the same book, it just stops the tag being read as one.
local ALIAS = {}
local function alias(bucket, tags)
    for _i, tag in ipairs(tags) do ALIAS[tag] = bucket end
end
alias("classics", { "classic", "classics", "classic literature", "classic fiction",
    "literary classic", "literary classics", "modern classic", "modern classics",
    "canonical literature", "great books" })
alias("drama", { "drama", "dramatic fiction", "family drama", "domestic fiction",
    "domestic drama", "womens fiction", "women fiction", "contemporary fiction",
    "contemporary", "family saga", "saga", "melodrama", "tragedy", "tragic fiction",
    "relationship fiction", "relationships", "urban fiction", "southern fiction" })
alias("mystery", { "mystery", "mysteries", "detective", "detective fiction", "crime",
    "crime fiction", "whodunit", "cozy mystery", "cosy mystery", "murder mystery",
    "noir", "police procedural", "private investigator", "sleuth", "amateur sleuth",
    "locked room mystery", "mystery thriller", "historical mystery", "crime thriller" })
alias("thriller", { "thriller", "thrillers", "suspense", "psychological thriller",
    "action thriller", "spy thriller", "espionage", "spy fiction", "political thriller",
    "techno thriller", "technothriller", "action", "action adventure",
    "adventure thriller", "survival thriller", "conspiracy thriller", "legal thriller",
    "medical thriller", "domestic thriller" })
alias("romance", { "romance", "romantic fiction", "contemporary romance",
    "historical romance", "paranormal romance", "romantic suspense", "rom com",
    "romantic comedy", "love story", "love stories", "chick lit", "dark romance",
    "erotic romance", "erotica", "romantasy", "new adult romance", "romance novel" })
alias("fantasy", { "fantasy", "epic fantasy", "high fantasy", "urban fantasy",
    "dark fantasy", "sword and sorcery", "magical realism", "paranormal",
    "paranormal fiction", "supernatural", "supernatural fiction", "fairy tale",
    "fairy tales", "fairytale", "dragons", "magic", "wizards", "witches", "fae",
    "vampires", "werewolves", "portal fantasy", "historical fantasy", "low fantasy",
    "grimdark", "gaslamp fantasy", "sword and planet" })
alias("science_fiction", { "science fiction", "sci fi", "scifi", "sf", "dystopian",
    "dystopia", "post apocalyptic", "apocalyptic", "cyberpunk", "space opera",
    "time travel", "aliens", "alien invasion", "first contact",
    "hard science fiction", "military science fiction", "steampunk", "biopunk",
    "solarpunk", "alternate history", "parallel universe", "robots",
    "artificial intelligence", "generation ship", "first contact fiction" })
alias("horror", { "horror", "gothic", "gothic fiction", "ghost story", "ghost stories",
    "ghosts", "haunted house", "occult", "cosmic horror", "horror fiction", "scary",
    "zombies", "splatterpunk", "folk horror", "body horror", "dark fiction" })
alias("historical_fiction", { "historical fiction", "historical", "historical novel",
    "period fiction", "period drama", "western", "western fiction", "war fiction",
    "military fiction", "historical adventure", "regency fiction" })
alias("literary_fiction", { "literary fiction", "literary", "literature",
    "contemporary literature", "modern literature", "book club fiction",
    "upmarket fiction", "character driven", "short stories", "short story",
    "short story collection", "short fiction", "literary novel" })
alias("young_adult", { "young adult", "ya", "young adult fiction", "teen", "teens",
    "teen fiction", "adolescent", "coming of age", "new adult", "ya fiction",
    "young adult novel" })
alias("childrens", { "childrens", "children", "childrens books", "kids", "kids books",
    "picture book", "picture books", "childrens picture book", "early reader",
    "chapter book", "chapter books", "middle grade", "juvenile", "juvenile fiction",
    "childrens fiction", "childrens literature", "bedtime story", "bedtime stories",
    "board book", "childrens novel" })
alias("biography", { "biography", "biographies", "autobiography", "memoir", "memoirs",
    "personal memoir", "true story", "life story", "diary", "diaries", "journals",
    "celebrity memoir", "sports memoir", "music memoir", "political memoir",
    "historical biography", "biographical fiction" })
alias("history", { "history", "historical nonfiction", "world history",
    "military history", "war", "wars", "ancient history", "modern history",
    "european history", "american history", "civil war", "world war ii", "wwii",
    "world war 2", "second world war", "first world war", "world war i", "wwi",
    "archaeology", "local history", "social history" })
alias("self_help", { "self help", "selfhelp", "personal development", "self improvement",
    "productivity", "habits", "mindfulness", "motivation", "motivational",
    "inspirational", "self care", "parenting", "personal finance", "wellness",
    "mental health", "fitness", "health and fitness", "time management",
    "communication skills" })
alias("business", { "business", "entrepreneurship", "entrepreneur", "startups",
    "startup", "marketing", "management", "leadership", "economics", "economy",
    "finance", "investing", "investment", "sales", "commerce", "corporate",
    "workplace", "career", "careers", "professional development", "negotiation",
    "real estate", "money", "accounting", "business and money" })
alias("science", { "science", "popular science", "natural science", "physics",
    "chemistry", "biology", "astronomy", "cosmology", "evolution", "nature",
    "natural history", "environment", "environmental", "climate", "ecology",
    "animals", "zoology", "botany", "mathematics", "maths", "math", "technology",
    "computers", "computer science", "engineering", "medicine", "medical",
    "neuroscience", "geology", "earth science", "space", "universe", "quantum",
    "science and nature", "health science" })
alias("cookbooks", { "cookbooks", "cookbook", "cooking", "recipes", "recipe book",
    "food", "food and drink", "baking", "cuisine", "culinary", "chef", "wine",
    "cocktails", "drinks", "vegetarian cooking", "vegan cooking" })
alias("comics", { "comics", "comic", "comic book", "comic books", "graphic novel",
    "graphic novels", "manga", "manhwa", "manhua", "webcomic", "comic strip",
    "comic strips", "graphic memoir", "bande dessinee", "comics and graphic novels" })
alias("poetry", { "poetry", "poems", "poem", "verse", "haiku", "sonnets",
    "spoken word", "poetry collection" })
alias("religion", { "religion", "religion and spirituality", "spirituality", "spiritual",
    "faith", "christianity", "christian", "islam", "muslim", "judaism", "jewish",
    "buddhism", "buddhist", "hinduism", "theology", "religious", "prayer",
    "meditation", "mysticism", "bible", "quran", "scripture", "new age",
    "astrology", "tarot", "philosophy of religion" })
alias("travel", { "travel", "travelogue", "travel memoir", "travel writing",
    "adventure travel", "tourism", "geography", "road trip", "exploration",
    "hiking", "outdoors", "camping", "mountaineering", "travel and tourism" })
alias("humour", { "humour", "humor", "comedy", "funny", "satire", "satirical",
    "parody", "jokes", "joke book", "wit", "humorous fiction", "comic fiction",
    "comic novel", "humor and entertainment" })
alias("general", { "fiction", "general fiction", "general", "nonfiction", "non fiction",
    "novel", "novels", "books", "book", "ebook", "ebooks", "audiobook", "adventure",
    "adventure fiction", "philosophy", "psychology", "politics", "political science",
    "law", "legal", "education", "reference", "art", "music", "sports", "sport",
    "photography", "film", "cinema", "television", "true crime", "mythology",
    "folklore", "lgbt", "lgbtq", "queer", "feminism", "gender", "sociology",
    "anthropology", "linguistics", "language", "languages", "romance languages",
    "crafts", "hobbies", "gardening", "pets", "dogs", "cats", "anthology",
    "essays", "essay collection", "novella", "illustrated" })

local function hasWord(tag, word)
    return (" " .. tag .. " "):find(" " .. word .. " ", 1, true) ~= nil
end
local function hasPhrase(tag, phrase)
    return (" " .. tag .. " "):find(" " .. phrase .. " ", 1, true) ~= nil
end

-- one normalized tag -> bucket, or nil when nothing in it is recognised
-- (an unrecognised tag is ignored, not read as general: another tag on the
-- same book may still name a real genre)
local function bucketForTag(tag)
    local exact = ALIAS[tag]
    if exact then return exact end
    -- phrases first, so "graphic novel memoir" is comics and
    -- "science fiction history" is science fiction, not history
    if hasPhrase(tag, "graphic novel") or hasPhrase(tag, "comic book")
            or hasWord(tag, "manga") or hasWord(tag, "manhwa")
            or hasWord(tag, "webcomic") then return "comics" end
    if hasPhrase(tag, "picture book") or hasPhrase(tag, "chapter book")
            or hasPhrase(tag, "middle grade") or hasWord(tag, "childrens")
            or hasWord(tag, "children") or hasWord(tag, "juvenile") then return "childrens" end
    if hasPhrase(tag, "young adult") or hasPhrase(tag, "coming of age")
            or hasPhrase(tag, "new adult") then return "young_adult" end
    if hasPhrase(tag, "science fiction") or hasPhrase(tag, "sci fi")
            or hasWord(tag, "dystopian") or hasPhrase(tag, "post apocalyptic")
            or hasPhrase(tag, "space opera") or hasPhrase(tag, "time travel")
            or hasWord(tag, "cyberpunk") then return "science_fiction" end
    if hasPhrase(tag, "self help") or hasPhrase(tag, "personal development") then
        return "self_help"
    end
    if hasWord(tag, "cookbook") or hasWord(tag, "cookbooks")
            or hasWord(tag, "recipes") or hasWord(tag, "cooking")
            or hasWord(tag, "baking") then return "cookbooks" end
    if hasWord(tag, "memoir") or hasWord(tag, "autobiography")
            or hasWord(tag, "biography") then return "biography" end
    if hasWord(tag, "mystery") or hasWord(tag, "detective")
            or hasWord(tag, "whodunit") then return "mystery" end
    if hasWord(tag, "thriller") or hasWord(tag, "suspense")
            or hasWord(tag, "espionage") then return "thriller" end
    if hasWord(tag, "romance") or hasWord(tag, "romantasy") then return "romance" end
    if hasWord(tag, "horror") or hasWord(tag, "gothic")
            or hasWord(tag, "haunted") then return "horror" end
    if hasWord(tag, "fantasy") or hasWord(tag, "magical")
            or hasWord(tag, "supernatural") or hasWord(tag, "paranormal") then
        return "fantasy"
    end
    if hasWord(tag, "poetry") or hasWord(tag, "poems") then return "poetry" end
    if hasWord(tag, "humour") or hasWord(tag, "humor") or hasWord(tag, "humorous")
            or hasWord(tag, "comedy")
            or hasWord(tag, "satire") then return "humour" end
    if hasWord(tag, "travel") or hasWord(tag, "travelogue") then return "travel" end
    if hasWord(tag, "business") or hasWord(tag, "marketing")
            or hasWord(tag, "entrepreneurship") then return "business" end
    if hasWord(tag, "classic") or hasWord(tag, "classics") then return "classics" end
    if hasWord(tag, "historical") then return "historical_fiction" end
    if hasWord(tag, "history") then return "history" end
    if hasWord(tag, "science") then return "science" end
    if hasWord(tag, "religion") or hasWord(tag, "spirituality")
            or hasWord(tag, "spiritual") or hasWord(tag, "faith") then
        return "religion"
    end
    if hasWord(tag, "literary") then return "literary_fiction" end
    if hasWord(tag, "drama") then return "drama" end
    if hasWord(tag, "comics") or hasWord(tag, "comic") then return "comics" end
    return nil
end
Placeholder._bucketForTag = function(tag) return bucketForTag(normalize(tag) or "") end

-- every tag on a record, in order, deduped: genres first (the source's own
-- genre order), then tags and the other fields a record may carry instead.
-- Entries may be strings or { name = ... } tables; a string field may hold
-- a comma / semicolon list.
local function tagsFor(rec)
    local out, seen = {}, {}
    local function take(value)
        if type(value) == "table" then
            local name = value.name or value.title
            if type(name) == "string" then take(name) return end
            for _i, v in ipairs(value) do take(v) end
        elseif type(value) == "string" then
            for part in (value .. ","):gmatch("(.-)[,;]") do
                local tag = normalize(part)
                if tag and not seen[tag] then
                    seen[tag] = true
                    out[#out + 1] = tag
                end
            end
        end
    end
    if type(rec) == "table" and (rec.genres or rec.tags or rec.genre or rec.tag
            or rec.categories or rec.category or rec.subjects or rec.subject) then
        take(rec.genres) take(rec.tags) take(rec.genre) take(rec.tag)
        take(rec.categories) take(rec.category) take(rec.subjects) take(rec.subject)
    else
        take(rec) -- a bare tag list / string, for tests and other callers
    end
    return out
end
Placeholder._tagsFor = tagsFor

function Placeholder.bucketFor(rec)
    local best, best_tier
    for _i, tag in ipairs(tagsFor(rec)) do
        local bucket = bucketForTag(tag)
        if bucket then
            local tier = TIER[bucket] or 5
            if not best_tier or tier < best_tier then
                best, best_tier = bucket, tier
                if tier == 1 then break end -- nothing outranks format/audience
            end
        end
    end
    return best or "general"
end

local function authorOf(rec)
    local names = {}
    local function take(value)
        if type(value) == "table" then
            local name = value.name or value.title
            if type(name) == "string" then take(name) return end
            for _i, v in ipairs(value) do take(v) end
        elseif type(value) == "string" and value ~= "" then
            names[#names + 1] = value
        end
    end
    take(rec.author)
    if #names == 0 then take(rec.authors) end
    return table.concat(names, ", ")
end

-- the stable identity a book's placeholder is hashed from: its id when it
-- has one (BookOrbit or local), else title + author, else its path
local function identityOf(rec)
    if type(rec) ~= "table" then return "unknown" end
    for _i, field in ipairs({ "bookorbit_id", "id", "local_id" }) do
        local id = rec[field]
        if type(id) == "number" and id ~= 0 then return "id:" .. tostring(id) end
        if type(id) == "string" and id ~= "" and id ~= "0" then return "id:" .. id end
    end
    local title = normalize(rec.title or rec.name)
    local author = normalize(authorOf(rec))
    if title or author then return "book:" .. (title or "") .. "|" .. (author or "") end
    local path = rec.filepath or rec.file or rec.path
    if type(path) == "string" and path ~= "" then return "path:" .. path end
    return "unknown"
end
Placeholder._identityOf = identityOf

-- djb2 kept inside 31 bits (exact in a Lua 5.1 double), mixed once so the
-- low bits the entry pick reads are not just the last characters hashed
local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483647 end
    h = (h * 48271) % 2147483647
    h = (h * 48271) % 2147483647
    return h
end
Placeholder._hash = hash

-- text, bucket, index. Deterministic: the same book always gets the same
-- entry in the same bucket, on every open and every device, with no state.
function Placeholder.textFor(rec)
    local bucket = Placeholder.bucketFor(rec)
    local list = Placeholder.entries[bucket] or Placeholder.entries.general
    local index = hash(bucket .. "|" .. identityOf(rec)) % #list + 1
    return list[index], bucket, index
end

return Placeholder
