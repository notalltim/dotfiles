{ self, ... }: { perSystem = _: { agenix-rekey.homeConfigurations = self.homeConfigurations; }; }
