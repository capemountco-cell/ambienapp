export type Mood = { id: string; name: string; tagline: string; top: string; bottom: string };

// The same twelve moods as the iPhone app and the server (musie-api's MOODS).
export const MOODS: Mood[] = [
  { id: "chill", name: "Chill", tagline: "Slow, warm, easy", top: "#2BB3A3", bottom: "#3B3F9E" },
  { id: "focus", name: "Focus", tagline: "Steady, few words", top: "#3D5A80", bottom: "#21A0C4" },
  { id: "happy", name: "Happy", tagline: "Bright and bouncy", top: "#FFB238", bottom: "#FF5D8F" },
  { id: "heartbreak", name: "Heartbreak", tagline: "For the 2am feelings", top: "#7B4BD1", bottom: "#1D2B6B" },
  { id: "workout", name: "Workout", tagline: "Fast, loud, no breaks", top: "#FF7A18", bottom: "#D7263D" },
  { id: "romance", name: "Romance", tagline: "Close and slow", top: "#FF6F91", bottom: "#7A2A6B" },
  { id: "party", name: "Party", tagline: "Turn it up", top: "#E83FB0", bottom: "#FF8A00" },
  { id: "latenight", name: "Late Night", tagline: "City lights, low volume", top: "#3A2D8F", bottom: "#0F0A24" },
  { id: "roadtrip", name: "Road Trip", tagline: "Windows down singalongs", top: "#F7B733", bottom: "#2F80ED" },
  { id: "rainy", name: "Rainy Day", tagline: "Soft and grey", top: "#6B7A8F", bottom: "#2C3E50" },
  { id: "confidence", name: "Confidence", tagline: "Main character energy", top: "#F9D423", bottom: "#E1306C" },
  { id: "throwback", name: "Throwback", tagline: "The ones you grew up on", top: "#11998E", bottom: "#A8E063" },
];

export const MIX_IDEAS = [
  "Dancing at the club",
  "Sunday morning coffee",
  "Late night drive",
  "Gym hype",
  "Rainy day reading",
  "Summer barbecue",
];
